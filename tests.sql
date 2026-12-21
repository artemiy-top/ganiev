-- Автотесты. Запуск после schema.sql:
-- psql -U postgres -d pxe_deploy -v ON_ERROR_STOP=1 -f tests.sql
-- Всё выполняется внутри транзакции и откатывается, база остаётся чистой.
BEGIN;
DO $$
DECLARE
    n int; v_host bigint; v_ivan bigint; v_anna_img bigint; v_ivan_img bigint;
BEGIN
    SELECT count(*) INTO n FROM authenticate('ivan', 'ivan123');
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL: вход с верным паролем'; END IF;
    RAISE NOTICE 'PASS: вход с верным паролем';

    SELECT count(*) INTO n FROM authenticate('IVAN', 'ivan123');
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL: логин без учёта регистра'; END IF;
    RAISE NOTICE 'PASS: логин без учёта регистра';

    SELECT count(*) INTO n FROM authenticate('ivan', 'wrong');
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL: неверный пароль принят'; END IF;
    RAISE NOTICE 'PASS: неверный пароль отклонён';

    SELECT count(*) INTO n FROM users WHERE password_hash IN ('admin123', 'ivan123', 'anna123');
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL: пароль хранится открытым текстом'; END IF;
    RAISE NOTICE 'PASS: пароли хранятся только как хэши';

    SELECT count(*) INTO n FROM my_images WHERE login = 'ivan' AND image = 'Win11-Бухгалтерия';
    IF n <> 1 THEN RAISE EXCEPTION 'FAIL: у ivan нет своего образа'; END IF;
    RAISE NOTICE 'PASS: пользователь видит свой образ';

    BEGIN
        INSERT INTO users (login, password_hash) VALUES ('ivan', 'x');
        RAISE EXCEPTION 'FAIL: дубликат логина принят';
    EXCEPTION WHEN unique_violation THEN RAISE NOTICE 'PASS: дубликат логина отклонён';
    END;

    BEGIN
        INSERT INTO users (login, password_hash) VALUES ('a b', 'x');
        RAISE EXCEPTION 'FAIL: плохой логин принят';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: плохой логин отклонён';
    END;

    BEGIN
        INSERT INTO images (name, os, file_path, size_bytes, sha256)
        VALUES ('bad', 'windows', '/x.wim', 1, 'not-a-hash');
        RAISE EXCEPTION 'FAIL: плохая контрольная сумма принята';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: плохая контрольная сумма отклонена';
    END;

    SELECT id INTO v_host FROM hosts WHERE hostname = 'pc-lab-04';
    SELECT id INTO v_ivan FROM users WHERE login = 'ivan';
    SELECT id INTO v_ivan_img FROM images WHERE name = 'Win11-Бухгалтерия';
    SELECT id INTO v_anna_img FROM images WHERE name = 'Win10-Дизайн';

    BEGIN
        INSERT INTO deployments (host_id, user_id, image_id) VALUES (v_host, v_ivan, v_anna_img);
        RAISE EXCEPTION 'FAIL: поставлен чужой образ';
    EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'PASS: чужой образ поставить нельзя';
    END;

    INSERT INTO deployments (host_id, user_id, image_id) VALUES (v_host, v_ivan, v_ivan_img);
    RAISE NOTICE 'PASS: установка своего образа создана';

    BEGIN
        INSERT INTO deployments (host_id, user_id, image_id) VALUES (v_host, v_ivan, v_ivan_img);
        RAISE EXCEPTION 'FAIL: вторая активная установка на хосте принята';
    EXCEPTION WHEN unique_violation THEN RAISE NOTICE 'PASS: вторая активная установка на хосте отклонена';
    END;

    RAISE NOTICE 'ВСЕ ТЕСТЫ ПРОЙДЕНЫ';
END $$;
ROLLBACK;
