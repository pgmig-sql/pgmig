-- Check previously declared dependencies. New requirements in arbitrary SQL
-- are checked by pkg_require as the script runs, in this same transaction.
CREATE OR REPLACE FUNCTION pkg_check_order(codes text[], versions text[], op text)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
  r record;
  provider int;
  consumer int;
  v text;
BEGIN
  IF 'pgmig'=ANY(codes) AND codes[1]<>'pgmig' THEN
    RAISE EXCEPTION 'Package pgmig must be first';
  END IF;
  IF op <> 'init' THEN
    SELECT x INTO v FROM unnest(codes) x WHERE NOT EXISTS (SELECT FROM pgmig.pkg WHERE code=x) LIMIT 1;
    IF FOUND THEN RAISE EXCEPTION 'Package % is not installed',v; END IF;
    IF 'pgmig'=ANY(codes) THEN
      SELECT code INTO v FROM pgmig.pkg WHERE NOT code=ANY(codes) LIMIT 1;
      IF FOUND THEN RAISE EXCEPTION 'Package pgmig is required by %',v; END IF;
    END IF;
  END IF;
  FOR r IN SELECT * FROM pgmig.pkg_required_by
           WHERE code::text=ANY(codes) OR required_by::text=ANY(codes)
  LOOP
    provider := array_position(codes,r.code::text);
    consumer := array_position(codes,r.required_by::text);
    IF provider >= consumer THEN
      RAISE EXCEPTION 'Package % must precede %',r.code,r.required_by;
    END IF;
    IF provider IS NOT NULL AND consumer IS NULL AND op <> 'init' THEN
      RAISE EXCEPTION 'Package % is required by %',r.code,r.required_by;
    END IF;
    IF op IN ('init','reinit') THEN
      v := coalesce(versions[provider],(SELECT version FROM pgmig.pkg WHERE code=r.code));
      IF v IS NULL OR (r.version::numeric>0 AND
           coalesce(pgmig.version2decimal(v),-1)<r.version::numeric) THEN
        RAISE EXCEPTION 'Package % needs % version %, got %',r.required_by,r.code,r.version,v;
      END IF;
    END IF;
  END LOOP;
  IF op <> 'init' THEN
    FOR i IN 1..cardinality(codes) LOOP
      PERFORM pgmig.pkg_check_drop(codes[i]::name,codes[i+1:]);
    END LOOP;
  END IF;
END $$;

-- Only existing tables can be locked up front. Include both sides of
-- foreign keys removed along with a package. Incoming FKs are refused
-- by pkg_check_drop unless the dependent schema is removed first.
CREATE OR REPLACE FUNCTION pkg_lock_targets(codes text[], op text, extra jsonb)
RETURNS TABLE(relid oid, ident text, requested text)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
  WITH owned AS (
    SELECT c.oid FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE op IN ('drop','erase','reinit') AND (n.nspname::text=ANY(codes)
      OR (op='erase' AND 'pgmig'=ANY(codes) AND n.nspname='pers'))
      AND c.relkind IN ('r','p')
  ), targets AS (
    SELECT oid AS id,'ACCESS EXCLUSIVE' AS mode FROM owned
    UNION ALL
    SELECT confrelid,'ACCESS EXCLUSIVE' FROM pg_constraint
     WHERE contype='f' AND conrelid IN (SELECT oid FROM owned)
    UNION ALL
    SELECT x.id,x.mode FROM jsonb_to_recordset(extra) AS x(id oid,mode text)
  )
  SELECT t.id,format('%I.%I',n.nspname,c.relname),
         -- ACCESS SHARE and ROW SHARE are subsumed by stronger modes.
         -- SHARE and ROW EXCLUSIVE together need SHARE ROW EXCLUSIVE.
         CASE WHEN bool_or(t.mode='ACCESS EXCLUSIVE') THEN 'ACCESS EXCLUSIVE'
              WHEN bool_or(t.mode='EXCLUSIVE') THEN 'EXCLUSIVE'
              WHEN bool_or(t.mode='SHARE ROW EXCLUSIVE') OR
                   (bool_or(t.mode='SHARE') AND bool_or(t.mode IN ('ROW EXCLUSIVE','SHARE UPDATE EXCLUSIVE')))
              THEN 'SHARE ROW EXCLUSIVE'
              WHEN bool_or(t.mode='SHARE') THEN 'SHARE'
              WHEN bool_or(t.mode='SHARE UPDATE EXCLUSIVE') THEN 'SHARE UPDATE EXCLUSIVE'
              WHEN bool_or(t.mode='ROW EXCLUSIVE') THEN 'ROW EXCLUSIVE'
              WHEN bool_or(t.mode='ROW SHARE') THEN 'ROW SHARE'
              ELSE 'ACCESS SHARE' END
    FROM targets t JOIN pg_class c ON c.oid=t.id JOIN pg_namespace n ON n.oid=c.relnamespace
    GROUP BY t.id,n.nspname,c.relname ORDER BY t.id
$$;

-- A single subtransaction covers the entire attempt, including the advisory
-- lock. No new locks survive a failed attempt. The caller owns the retry loop.
CREATE OR REPLACE FUNCTION pkg_acquire(codes text[], op text, extra jsonb)
RETURNS text LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
  t record;
  before_plan jsonb;
  after_plan jsonb;
  target oid;
  label text := 'pgmig';
  requested text := 'advisory';
  holders text;
BEGIN
  IF NOT pg_try_advisory_xact_lock(1885826409,1) THEN
    RAISE lock_not_available;
  END IF;
  IF EXISTS (
    SELECT FROM jsonb_to_recordset(extra) AS x(id oid,name text,mode text)
    LEFT JOIN pg_class c ON c.oid=x.id LEFT JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE c.oid IS NULL OR c.relkind NOT IN ('r','p')
       OR x.name IS DISTINCT FROM format('%I.%I',n.nspname,c.relname)
       OR x.mode IS NULL OR x.mode NOT IN ('ACCESS SHARE','ROW SHARE','ROW EXCLUSIVE',
        'SHARE UPDATE EXCLUSIVE','SHARE','SHARE ROW EXCLUSIVE','EXCLUSIVE','ACCESS EXCLUSIVE')
  ) THEN
    RAISE EXCEPTION 'Invalid or stale relation in lock plan';
  END IF;
  SELECT jsonb_agg(x ORDER BY relid) INTO before_plan
    FROM pgmig.pkg_lock_targets(codes,op,extra) x;
  FOR t IN SELECT * FROM jsonb_to_recordset(before_plan)
      AS x(relid oid,ident text,requested text) ORDER BY relid
  LOOP
    target := t.relid;
    label := t.ident;
    requested := t.requested;
    EXECUTE format('LOCK TABLE ONLY %s IN %s MODE NOWAIT',label,requested);
  END LOOP;
  SELECT jsonb_agg(x ORDER BY relid) INTO after_plan
    FROM pgmig.pkg_lock_targets(codes,op,extra) x;
  IF before_plan IS DISTINCT FROM after_plan THEN
    RAISE EXCEPTION 'Lock plan changed while acquiring locks';
  END IF;
  RETURN NULL;
EXCEPTION WHEN lock_not_available THEN
  SELECT string_agg(format('pid=%s mode=%s',l.pid,l.mode),', ') INTO holders
    FROM pg_locks l WHERE l.database=(SELECT oid FROM pg_database WHERE datname=current_database())
    AND l.granted AND l.pid IS DISTINCT FROM pg_backend_pid()
    AND ((l.locktype='relation' AND l.relation=target) OR
         (target IS NULL AND l.locktype='advisory' AND l.classid=1885826409 AND l.objid=1 AND l.objsubid=2));
  RETURN format('target=%s mode=%s holders=[%s]',label,requested,holders);
END $$;
