// PXE Deploy: backend на ASP.NET Core (minimal API). Запуск: dotnet run
using System.Collections.Concurrent;
using System.Security.Cryptography;
using Npgsql;

// строка подключения к PostgreSQL (пароль лучше задать переменной окружения PXE_DB)
var connStr = Environment.GetEnvironmentVariable("PXE_DB")
    ?? "Host=localhost;Port=7777;Database=ntlite_site;Username=postgres;Password=CHANGE_ME";
var server = Environment.GetEnvironmentVariable("PXE_SERVER") ?? "192.168.10.2"; // IP сервера-модуля
var tokens = new ConcurrentDictionary<string, (string login, DateTime exp)>();

var builder = WebApplication.CreateBuilder(args);
builder.WebHost.UseUrls(Environment.GetEnvironmentVariable("PXE_URLS") ?? "http://127.0.0.1:8000");
var app = builder.Build();
app.UseDefaultFiles();
app.UseStaticFiles();   // сайт лежит в wwwroot/index.html

// ---------- база ----------
NpgsqlConnection Open() { var c = new NpgsqlConnection(connStr); c.Open(); return c; }

void Run(string sql, params (string, object?)[] p)
{
    using var c = Open(); using var cmd = c.CreateCommand(); cmd.CommandText = sql;
    foreach (var (k, v) in p) cmd.Parameters.AddWithValue(k, v ?? DBNull.Value);
    cmd.ExecuteNonQuery();
}

List<Dictionary<string, object?>> Rows(string sql, params (string, object?)[] p)
{
    using var c = Open(); using var cmd = c.CreateCommand(); cmd.CommandText = sql;
    foreach (var (k, v) in p) cmd.Parameters.AddWithValue(k, v ?? DBNull.Value);
    using var r = cmd.ExecuteReader(); var list = new List<Dictionary<string, object?>>();
    while (r.Read())
    {
        var row = new Dictionary<string, object?>();
        for (int i = 0; i < r.FieldCount; i++) row[r.GetName(i)] = r.IsDBNull(i) ? null : r.GetValue(i);
        list.Add(row);
    }
    return list;
}

string Hash(string pw, string saltHex) =>
    Convert.ToHexString(Rfc2898DeriveBytes.Pbkdf2(pw, Convert.FromHexString(saltHex), 200_000, HashAlgorithmName.SHA256, 32));

void AddUser(string login, string name, string role, string pw, string image)
{
    var salt = Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
    Run("INSERT INTO users(login,name,role,salt,hash,image) VALUES(@l,@n,@r,@s,@h,@i)", ("@l", login), ("@n", name), ("@r", role), ("@s", salt), ("@h", Hash(pw, salt)), ("@i", string.IsNullOrEmpty(image) ? null : image));
}

void Log(string who, string action) => Run("INSERT INTO audit(who,action) VALUES(@w,@a)", ("@w", who), ("@a", action));

// таблицы создаются скриптом schema.sql (выполните его в DBeaver до первого запуска)
if (Rows("SELECT 1 FROM users WHERE login='admin'").Count == 0)
    AddUser("admin", "Администратор", "admin", "admin", "");   // СМЕНИТЕ пароль после первого входа

// ---------- авторизация ----------
Dictionary<string, object?>? Current(HttpRequest r)
{
    var t = r.Headers.Authorization.ToString().Replace("Bearer ", "");
    if (!tokens.TryGetValue(t, out var v) || v.exp < DateTime.UtcNow) return null;
    return Rows("SELECT * FROM users WHERE login=@l", ("@l", v.login)).FirstOrDefault();
}
bool IsAdmin(Dictionary<string, object?>? u) => u is not null && (string?)u["role"] == "admin";

// ---------- API ----------
app.MapPost("/api/login", IResult (LoginIn b) =>
{
    var u = Rows("SELECT * FROM users WHERE login=@l", ("@l", b.Login)).FirstOrDefault();
    if (u is null || !CryptographicOperations.FixedTimeEquals(
            Convert.FromHexString((string)u["hash"]!), Convert.FromHexString(Hash(b.Password, (string)u["salt"]!))))
    {
        Log(b.Login, "неудачный вход");
        return Results.Json(new { error = "Неверный логин или пароль" }, statusCode: 401);
    }
    var t = Convert.ToBase64String(RandomNumberGenerator.GetBytes(32));
    tokens[t] = (b.Login, DateTime.UtcNow.AddHours(8));
    Log(b.Login, "вход");
    return Results.Ok(new { token = t, role = u["role"], name = u["name"], image = u["image"] });
});

app.MapGet("/api/hosts", IResult (HttpRequest r) =>
    IsAdmin(Current(r)) ? Results.Ok(Rows("SELECT * FROM hosts")) : Results.StatusCode(403));

app.MapPost("/api/hosts", IResult (HttpRequest r, HostIn b) =>
{
    var u = Current(r); if (!IsAdmin(u)) return Results.StatusCode(403);
    Run("INSERT INTO hosts(mac,name) VALUES(@m,@n) ON CONFLICT(mac) DO UPDATE SET name=@n", ("@m", b.Mac.ToLower()), ("@n", b.Name));
    Log((string)u!["login"]!, $"добавлен хост {b.Mac}");
    return Results.Ok(new { ok = true });
});

app.MapPost("/api/jobs", IResult (HttpRequest r, JobIn b) =>
{
    var u = Current(r); if (u is null) return Results.StatusCode(401);
    if (!IsAdmin(u) && b.Image != (string?)u["image"]) return Results.Json(new { error = "Можно ставить только свой образ" }, statusCode: 403);
    var mac = b.Mac.ToLower();
    Run("INSERT INTO hosts(mac,name) VALUES(@m,@m) ON CONFLICT DO NOTHING", ("@m", mac));
    Run("INSERT INTO jobs(mac,kind,image) VALUES(@m,@k,@i)", ("@m", mac), ("@k", b.Kind), ("@i", string.IsNullOrEmpty(b.Image) ? null : b.Image));
    Run("UPDATE hosts SET status='installing', owner=@o WHERE mac=@m", ("@o", u["login"]), ("@m", mac));
    Log((string)u["login"]!, $"задача {b.Kind}/{b.Image} для {mac}");
    return Results.Ok(new { ok = true });
});

app.MapDelete("/api/jobs/{mac}", IResult (HttpRequest r, string mac) =>
{
    var u = Current(r); if (!IsAdmin(u)) return Results.StatusCode(403);
    Run("UPDATE jobs SET done=TRUE WHERE mac=@m AND done=FALSE", ("@m", mac.ToLower()));
    Run("UPDATE hosts SET status='waiting' WHERE mac=@m", ("@m", mac.ToLower()));
    Log((string)u!["login"]!, $"сброс PXE {mac}");
    return Results.Ok(new { ok = true });
});

app.MapPost("/api/users", IResult (HttpRequest r, UserIn b) =>
{
    var u = Current(r); if (!IsAdmin(u)) return Results.StatusCode(403);
    AddUser(b.Login, b.Name, b.Role, b.Password, b.Image);
    Log((string)u!["login"]!, $"создан пользователь {b.Login}");
    return Results.Ok(new { ok = true });
});

app.MapGet("/api/audit", IResult (HttpRequest r) =>
    IsAdmin(Current(r)) ? Results.Ok(Rows("SELECT * FROM audit ORDER BY ts DESC LIMIT 200")) : Results.StatusCode(403));

// клиент вызывает в конце установки (SetupComplete.cmd / late-commands)
app.MapPost("/api/installed/{mac}", IResult (string mac, string? ip) =>
{
    Run("UPDATE jobs SET done=TRUE WHERE mac=@m AND done=FALSE", ("@m", mac.ToLower()));
    Run("UPDATE hosts SET status='online', ip=@ip WHERE mac=@m", ("@ip", ip ?? ""), ("@m", mac.ToLower()));
    return Results.Ok(new { ok = true });
});

// главная фишка: персональный iPXE-скрипт по MAC
app.MapGet("/boot.ipxe", IResult (string mac) =>
{
    var j = Rows("SELECT * FROM jobs WHERE mac=@m AND done=FALSE ORDER BY id LIMIT 1", ("@m", mac.ToLower())).FirstOrDefault();
    var b = $"http://{server}";
    string s;
    if (j is null) s = "#!ipxe\necho Нет задачи для этого MAC, загрузка с диска\nexit\n";
    else if ((string?)j["kind"] == "windows") s = $"""
        #!ipxe
        kernel {b}/wimboot
        initrd {b}/winpe/boot/bcd           BCD
        initrd {b}/winpe/boot/boot.sdi      boot.sdi
        initrd {b}/winpe/sources/boot.wim   boot.wim
        initrd {b}/winpe/startnet-{j["image"]}.cmd startnet.cmd
        boot
        """;
    else if ((string?)j["kind"] == "linux") s = $"""
        #!ipxe
        kernel {b}/ubuntu/vmlinuz ip=dhcp url={b}/ubuntu/ubuntu-24.04-live-server.iso autoinstall ds=nocloud-net;s={b}/autoinstall/
        initrd {b}/ubuntu/initrd
        boot
        """;
    else s = $"#!ipxe\nkernel {b}/livecd/vmlinuz boot=live fetch={b}/livecd/filesystem.squashfs\ninitrd {b}/livecd/initrd\nboot\n";
    return Results.Text(s, "text/plain; charset=utf-8");
});

app.Run();

record LoginIn(string Login, string Password);
record HostIn(string Mac, string Name = "");
record JobIn(string Mac, string Kind, string Image = "");   // Kind: windows | linux | livecd
record UserIn(string Login, string Name, string Password, string Role = "user", string Image = "");