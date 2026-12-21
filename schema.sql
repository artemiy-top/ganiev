-- PXE Deploy: схема PostgreSQL 13+ (запускать в ПУСТОЙ базе)
-- Запуск: psql -U postgres -d pxe_deploy -v ON_ERROR_STOP=1 -f schema.sql
BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;  -- crypt() и gen_salt() для хэшей паролей

CREATE TYPE user_role     AS ENUM ('admin', 'user');
CREATE TYPE os_family     AS ENUM ('windows', 'linux');
CREATE TYPE host_status   AS ENUM ('new', 'waiting_pxe', 'installing', 'ready', 'error');
CREATE TYPE deploy_status AS ENUM ('queued', 'pxe_booting', 'installing', 'ssh_setup', 'done', 'failed', 'cancelled');

-- Пользователи сайта. Пароли хранятся только в виде bcrypt-хэша.
CREATE TABLE users (
    id                   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    login                text        NOT NULL CHECK (login ~ '^[a-z0-9._-]{3,32}$'),
    password_hash        text        NOT NULL,
    role                 user_role   NOT NULL DEFAULT 'user',
    must_change_password boolean     NOT NULL DEFAULT true,
    is_active            boolean     NOT NULL DEFAULT true,
    created_at           timestamptz NOT NULL DEFAULT now(),
    last_login_at        timestamptz
);
CREATE UNIQUE INDEX users_login_key ON users (lower(login));

-- Образы (WIM/ISO), собранные в NTLite или взятые для Linux.
CREATE TABLE images (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name        text        NOT NULL UNIQUE,
    os          os_family   NOT NULL,
    file_path   text        NOT NULL,
    size_bytes  bigint      NOT NULL CHECK (size_bytes > 0),
    sha256      text        NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
    description text,
    built_with  text        NOT NULL DEFAULT 'NTLite',
    created_at  timestamptz NOT NULL DEFAULT now()
);

-- Какой образ какому пользователю назначен.
CREATE TABLE user_images (
    user_id     bigint      NOT NULL REFERENCES users(id)  ON DELETE CASCADE,
    image_id    bigint      NOT NULL REFERENCES images(id) ON DELETE RESTRICT,
    assigned_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, image_id)
);

-- Компьютеры в сети.
CREATE TABLE hosts (
    id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    hostname        text        NOT NULL UNIQUE,
    mac             macaddr     NOT NULL UNIQUE,
    ip              inet,
    os_name         text,
    status          host_status NOT NULL DEFAULT 'new',
    ssh_enabled     boolean     NOT NULL DEFAULT false,
    ssh_fingerprint text,
    last_seen_at    timestamptz,
    created_at      timestamptz NOT NULL DEFAULT now()
);

-- Установки. Образ можно поставить только тот, что назначен этому пользователю.
CREATE TABLE deployments (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    host_id     bigint        NOT NULL REFERENCES hosts(id) ON DELETE RESTRICT,
    user_id     bigint        NOT NULL,
    image_id    bigint        NOT NULL,
    status      deploy_status NOT NULL DEFAULT 'queued',
    started_at  timestamptz   NOT NULL DEFAULT now(),
    finished_at timestamptz,
    log         text          NOT NULL DEFAULT '',
    FOREIGN KEY (user_id, image_id) REFERENCES user_images (user_id, image_id),
    CHECK (finished_at IS NULL OR finished_at >= started_at)
);
-- На одном хосте одновременно только одна активная установка.
CREATE UNIQUE INDEX one_active_deploy_per_host ON deployments (host_id)
    WHERE status IN ('queued', 'pxe_booting', 'installing', 'ssh_setup');
CREATE INDEX deployments_user_idx ON deployments (user_id);

-- Журнал действий.
CREATE TABLE audit_log (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id    bigint REFERENCES users(id) ON DELETE SET NULL,
    action     text        NOT NULL,
    details    jsonb       NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- Создание пользователя: пароль сразу хэшируется.
CREATE FUNCTION create_user(p_login text, p_password text, p_role user_role DEFAULT 'user')
RETURNS bigint LANGUAGE sql AS $$
    INSERT INTO users (login, password_hash, role)
    VALUES (p_login, crypt(p_password, gen_salt('bf', 12)), p_role)
    RETURNING id;
$$;

-- Проверка логина и пароля: возвращает строку при успехе, пусто при ошибке.
CREATE FUNCTION authenticate(p_login text, p_password text)
RETURNS TABLE (user_id bigint, role user_role, must_change_password boolean)
LANGUAGE sql STABLE AS $$
    SELECT u.id, u.role, u.must_change_password
    FROM users u
    WHERE lower(u.login) = lower(p_login)
      AND u.is_active
      AND u.password_hash = crypt(p_password, u.password_hash);
$$;

-- Что видит пользователь на экране «Мой образ».
CREATE VIEW my_images AS
SELECT u.login, i.name AS image, i.os, i.size_bytes, i.description
FROM user_images ui
JOIN users u  ON u.id = ui.user_id
JOIN images i ON i.id = ui.image_id;

-- Демо-данные (замените пути и контрольные суммы на свои, пароли смените)
SELECT create_user('admin', 'admin123', 'admin');
SELECT create_user('ivan',  'ivan123');
SELECT create_user('anna',  'anna123');

INSERT INTO images (name, os, file_path, size_bytes, sha256, description) VALUES
 ('Win11-Бухгалтерия', 'windows', '/srv/pxe/images/win11-buh.wim', 4402341478, repeat('a', 64), 'Windows 11 Pro, офисная сборка'),
 ('Win10-Дизайн',      'windows', '/srv/pxe/images/win10-design.wim', 5690831667, repeat('b', 64), 'Windows 10 Pro, графические программы'),
 ('Win11-Лаборатория', 'windows', '/srv/pxe/images/win11-lab.wim', 4080218931, repeat('c', 64), 'Windows 11 Pro, учебная сборка');

INSERT INTO user_images (user_id, image_id)
SELECT u.id, i.id FROM users u JOIN images i
  ON (u.login, i.name) IN (('ivan', 'Win11-Бухгалтерия'), ('anna', 'Win10-Дизайн'));

INSERT INTO hosts (hostname, mac, ip, os_name, status, ssh_enabled) VALUES
 ('srv-web-01',   '52:54:00:a1:10:01', '192.168.1.21', 'Ubuntu 24.04',        'ready',       true),
 ('pc-office-07', '52:54:00:a1:10:07', '192.168.1.47', 'Windows 11',          'installing',  false),
 ('srv-db-02',    '52:54:00:a1:10:02', '192.168.1.22', 'Debian 12',           'ready',       true),
 ('pc-lab-03',    '52:54:00:a1:10:13', '192.168.1.63', 'Windows Server 2022', 'error',       false),
 ('pc-lab-04',    '52:54:00:a1:10:14', '192.168.1.64', 'Ubuntu 24.04',        'waiting_pxe', false);

COMMIT;
