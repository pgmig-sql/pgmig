/*
    Copyright (c) 2010-2018 Tender.Pro team <it@tender.pro>
    Use of this source code is governed by a MIT-style
    license that can be found in the LICENSE file.

    Компиляция и установка пакетов
*/

-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg(a_code TEXT) RETURNS SETOF pkg STABLE LANGUAGE 'sql' AS
$_$
  -- a_code:  пакет
  SELECT * FROM pgmig.pkg WHERE code = $1;
$_$;

-- ----------------------------------------------------------------------------
-- v0.34 stored manual wsd rules. Preserve the tables for inspection,
-- but never replay their SQL against another schema.
DROP FUNCTION IF EXISTS pgmig.pkg_references(boolean, name);

-- Register installations and check removals before running cleanup.
CREATE OR REPLACE FUNCTION pkg_op_before(
  a_op      pgmig.t_pkg_op
, a_code    name
, a_version TEXT
, a_repo    TEXT
) RETURNS VOID VOLATILE LANGUAGE 'plpgsql' AS
$_$
  DECLARE
    r_pkg          pgmig.pkg%ROWTYPE;
    v_pkgs         TEXT;
  BEGIN
    SELECT INTO r_pkg * FROM pgmig.pkg(a_code);
    IF NOT FOUND THEN
      -- pkg does not exist
      IF a_op <> 'init' THEN
          RAISE EXCEPTION 'Package % does not exist, only init is possible', a_code;
      END IF;
      INSERT INTO pgmig.pkg (id, code, version, repo, op) VALUES
        (NEXTVAL('pgmig.pkg_id_seq'), a_code, a_version, a_repo, a_op)
        RETURNING * INTO r_pkg
      ;
      INSERT INTO pgmig.pkg_log (id, code, op, version, repo, created_at, updated_at)
        VALUES (r_pkg.*);
      IF NOT pgmig.schema_exists(a_code) THEN
        EXECUTE format('CREATE SCHEMA IF NOT EXISTS %1$I', a_code);
      END IF;
      PERFORM pgmig.search_path_set(a_code);
      RETURN;
    END IF;

    -- pkg already exists, update on init
    IF a_op = 'init' THEN
      UPDATE pgmig.pkg SET
        id         = NEXTVAL('pgmig.pkg_id_seq') -- runs after rule
      , version    = a_version
      , repo       = a_repo
      , updated_at = now()
      , op         = a_op
      WHERE code = a_code
        RETURNING * INTO r_pkg
      ;
      INSERT INTO pgmig.pkg_log (id, code, op, version, repo, created_at, updated_at)
        VALUES (r_pkg.*);
      PERFORM pgmig.search_path_set(a_code);
    ELSIF a_op IN ('drop', 'erase') THEN
      IF a_code = 'pgmig' THEN
        SELECT INTO v_pkgs
          array_to_string(array_agg(code::TEXT),', ')
          FROM pgmig.pkg
          WHERE code <> a_code
        ;
      ELSE
        SELECT INTO v_pkgs
          array_to_string(array_agg(required_by::TEXT),', ')
          FROM pgmig.pkg_required_by
          WHERE code = a_code
        ;
      END IF;
      IF v_pkgs IS NOT NULL THEN
        RAISE EXCEPTION 'Package % is required by others (%)', a_code, v_pkgs;
      END IF;
      IF a_code = 'pgmig' AND a_op = 'drop' AND
         EXISTS (SELECT FROM pgmig.pkg_script_protected) THEN
        RAISE EXCEPTION 'Cannot drop pgmig: once script history still exists';
      END IF;
      IF EXISTS (SELECT FROM pgmig.pkg_default_protected WHERE pkg=a_code OR a_code='pgmig')
         OR EXISTS (SELECT FROM pgmig.pkg_fkey_protected WHERE pkg=a_code OR a_code='pgmig')
         OR EXISTS (SELECT FROM pgmig.pkg_fkey_required_by WHERE pkg=a_code OR required_by=a_code OR a_code='pgmig') THEN
        RAISE EXCEPTION 'Package % has legacy reference records, migrate them explicitly',a_code;
      END IF;
      IF a_code = 'pers' THEN RAISE EXCEPTION 'Reserved schema pers'; END IF;
      IF a_code = 'pgmig' AND a_op = 'erase' THEN
        PERFORM pgmig.pkg_check_drop('pers');
      END IF;
      PERFORM pgmig.pkg_check_drop(a_code);
    END IF;
  END;
$_$;

-- ----------------------------------------------------------------------------
-- Register the first core installation or complete a package operation.
CREATE OR REPLACE FUNCTION pkg_op_after(
  a_op         pgmig.t_pkg_op
, a_code       name
, a_version TEXT -- used only after pgmig init
, a_repo    TEXT -- used only after pgmig init
) RETURNS VOID VOLATILE LANGUAGE 'plpgsql' AS
$_$
  -- a_op:           стадия
  -- a_code:         пакет
  DECLARE
    r_pkg          pgmig.pkg%ROWTYPE;
  BEGIN
    r_pkg := pgmig.pkg(a_code);
    CASE a_op
      WHEN 'init' THEN
        IF r_pkg IS NULL THEN
          -- pgmig only
          INSERT INTO pgmig.pkg (id, code, version, repo, op) VALUES 
            (NEXTVAL('pgmig.pkg_id_seq'), a_code, a_version, a_repo, a_op)
            RETURNING * INTO r_pkg
          ;
          INSERT INTO pgmig.pkg_log (id, code, op, version, repo, created_at, updated_at)
            VALUES (r_pkg.*);
        END IF;

        UPDATE pgmig.pkg SET updated_at = now() WHERE code = a_code;
      WHEN 'drop', 'erase' THEN
        INSERT INTO pgmig.pkg_log (id, code, version, repo, op) VALUES 
            (NEXTVAL('pgmig.pkg_id_seq'), a_code, r_pkg.version, r_pkg.repo, a_op);
        IF a_op = 'erase' THEN
          DELETE FROM pgmig.pkg_script_protected  WHERE pkg = a_code;
        END IF;
        DELETE FROM pgmig.pkg_required_by         WHERE required_by = a_code;
        DELETE FROM pgmig.pkg WHERE code = a_code;
        IF pgmig.schema_exists(a_code) THEN
          IF to_regprocedure(format('%I.cleanup(bool)', a_code)) IS NOT NULL THEN
            EXECUTE format('SELECT %1$I.cleanup($1)',a_code) USING (a_op = 'erase');
          ELSE
            PERFORM pgmig.pkg_drop_schema(a_code);
          END IF;
        END IF;
    END CASE;
    RETURN;
  END;
$_$;

-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_log_external_files(a_code NAME, a_files TEXT[])
  RETURNS VOID LANGUAGE sql AS
$_$
  UPDATE pgmig.pkg_log SET external_files = a_files
    WHERE id = (SELECT id FROM pgmig.pkg WHERE code = a_code);
$_$;
SELECT pgmig.comment('f', 'pkg_log_external_files', 'Record external SQL files after pkg_op_after in the same transaction');

-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_version(a_code NAME)
  RETURNS SETOF TEXT LANGUAGE 'sql' AS
$_$
SELECT version FROM pgmig.pkg WHERE code = $1
$_$;

-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION current_version(a_code NAME, a_version DECIMAL)
  RETURNS VOID LANGUAGE 'plpgsql' AS
$_$
DECLARE
  v_ver DECIMAL;
BEGIN
  SELECT INTO v_ver version FROM pgmig.pkg WHERE code = a_code;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cannot get version of unknown package (%)', a_code;
  ELSIF v_ver > a_version THEN
    RAISE EXCEPTION 'Newest lib version (%) loaded already', v_ver;
  ELSIF v_ver < a_version THEN
    UPDATE pgmig.pkg SET version = a_version WHERE code = a_code;
  END IF;
END
$_$;


-- 1.2 -> 1.02, 1.20 -> 1.2, 1.02 -> 1.02
CREATE OR REPLACE FUNCTION version2decimal(a_version TEXT) RETURNS DECIMAL IMMUTABLE LANGUAGE sql AS
$_$
  SELECT regexp_replace(substring(a_version from '^v(\d+\.\d+)'),'\.(\d)$','.0\1')::decimal;
$_$;

-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_require(a_require NAME, a_version DECIMAL DEFAULT 0)
  RETURNS VOID LANGUAGE 'plpgsql' AS
$_$
DECLARE
  v_code TEXT := current_schema();
  v_ver DECIMAL;
BEGIN
  SELECT INTO v_ver pgmig.version2decimal(version) FROM pgmig.pkg WHERE code = a_require;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Package % requires %, which does not exist', v_code, a_require;
  ELSIF a_version>0 AND coalesce(v_ver,-1) < a_version THEN
    RAISE EXCEPTION 'Package (%) requires v% of %, but there is only v%', v_code, a_version, a_require, v_ver;
  END IF;

  SELECT INTO v_ver version FROM pgmig.pkg_required_by WHERE required_by = v_code AND code = a_require;
  IF NOT FOUND THEN
    INSERT INTO pgmig.pkg_required_by (code, required_by, version)
      VALUES (a_require, v_code, a_version)
    ;
  ELSIF v_ver < a_version THEN
    UPDATE pgmig.pkg_required_by SET version = a_version
      WHERE code = a_require AND required_by = v_code
    ;
  END IF;
END
$_$;

-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION script_protected(
  a_pkg TEXT
, a_file TEXT
) RETURNS SETOF TEXT STABLE LANGUAGE sql AS $_$
  SELECT csum FROM pgmig.pkg_script_protected WHERE pkg = a_pkg AND file = a_file;
$_$;

-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION script_protect(
  a_pkg TEXT
, a_file TEXT
, a_md5 TEXT
) RETURNS VOID VOLATILE LANGUAGE sql AS $_$
    INSERT INTO pgmig.pkg_script_protected (pkg, file, csum) VALUES (a_pkg, a_file, a_md5);
$_$;


-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION raise_on_errors(errors TEXT) RETURNS void LANGUAGE 'plpgsql' AS
$_$
BEGIN
  IF errors <> '' THEN
    RAISE EXCEPTION E'\n%', errors;
  END IF;
END
$_$;
