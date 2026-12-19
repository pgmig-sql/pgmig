-- Check dependencies before running even a package-defined cleanup hook.
-- Follow internal objects (including row/array types and rewrite rules).
CREATE OR REPLACE FUNCTION pkg_check_drop(a_code name, removed_first text[] DEFAULT ARRAY[]::text[]) RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
DECLARE
  problem text;
BEGIN
  IF a_code = 'public' OR a_code LIKE 'pg\_%' THEN
    RAISE EXCEPTION 'Refusing to drop reserved schema %', a_code;
  END IF;
  WITH RECURSIVE refs(classid, objid, subid) AS (
    SELECT 'pg_namespace'::regclass::oid, to_regnamespace(quote_ident(a_code))::oid, 0
    UNION
    SELECT d.classid, d.objid, d.objsubid
    FROM refs r JOIN pg_depend d
      ON d.refclassid=r.classid AND d.refobjid=r.objid
      AND (r.subid=0 OR r.subid=d.refobjsubid)
  ), owners AS (
    SELECT r.*, CASE r.classid
      WHEN 'pg_rewrite'::regclass THEN (SELECT ev_class FROM pg_rewrite WHERE oid=r.objid)
      WHEN 'pg_attrdef'::regclass THEN (SELECT adrelid FROM pg_attrdef WHERE oid=r.objid)
      WHEN 'pg_trigger'::regclass THEN (SELECT tgrelid FROM pg_trigger WHERE oid=r.objid)
      WHEN 'pg_policy'::regclass THEN (SELECT polrelid FROM pg_policy WHERE oid=r.objid)
      WHEN 'pg_constraint'::regclass THEN (SELECT conrelid FROM pg_constraint WHERE oid=r.objid)
    END AS rel
    FROM refs r WHERE r.classid <> 'pg_namespace'::regclass
  )
  SELECT pg_describe_object(o.classid,o.objid,o.subid) INTO problem
  FROM owners o
  LEFT JOIN pg_class c ON c.oid=o.rel
  LEFT JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE NOT EXISTS (SELECT FROM pg_trigger t WHERE o.classid='pg_trigger'::regclass
                      AND t.oid=o.objid AND t.tgisinternal AND t.tgconstraint<>0)
    AND NOT EXISTS (SELECT FROM pg_class i WHERE o.classid='pg_class'::regclass AND i.oid=o.objid AND i.relnamespace='pg_toast'::regnamespace)
    AND coalesce(quote_ident(n.nspname),(pg_identify_object(o.classid,o.objid,o.subid)).schema)
          IS DISTINCT FROM quote_ident(a_code)
    AND NOT EXISTS (
      SELECT FROM unnest(removed_first) s
      WHERE quote_ident(s)=coalesce(quote_ident(n.nspname),(pg_identify_object(o.classid,o.objid,o.subid)).schema)
    )
  ORDER BY o.classid='pg_trigger'::regclass, 1
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'Cannot remove package %: dependent object %', a_code, problem;
  END IF;
END $$;

-- Drop objects leaf first. RESTRICT also protects against dependencies
-- created between the catalog check and DDL. Unknown kinds fail closed.
CREATE OR REPLACE FUNCTION pkg_drop_schema(a_code name) RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
DECLARE
  ns oid := to_regnamespace(quote_ident(a_code));
  obj record;
  progress boolean;
  blocked text;
BEGIN
  LOOP
    progress := false;
    blocked := NULL;
    FOR obj IN
      SELECT 'ROUTINE' AS kind, p.oid::regprocedure::text AS ident
        FROM pg_proc p WHERE pronamespace=ns AND prokind <> 'a'
      UNION ALL
      SELECT CASE relkind WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW'
                          WHEN 'S' THEN 'SEQUENCE' ELSE 'TABLE' END,
             c.oid::regclass::text
        FROM pg_class c WHERE relnamespace=ns AND relkind IN ('v','m','S','r','p')
      UNION ALL
      SELECT CASE WHEN typtype='d' THEN 'DOMAIN' ELSE 'TYPE' END,
             format('%I.%I',a_code,typname)
        FROM pg_type t WHERE typnamespace=ns AND
          (typtype IN ('e','d','r') OR (typtype='c' AND
             EXISTS (SELECT FROM pg_class WHERE oid=t.typrelid AND relkind='c')))
    LOOP
      BEGIN
        EXECUTE format('DROP %s IF EXISTS %s RESTRICT',obj.kind,obj.ident);
        progress := true;
      EXCEPTION WHEN dependent_objects_still_exist THEN
        blocked := SQLERRM;
      END;
    END LOOP;
    EXIT WHEN blocked IS NULL;
    IF NOT progress THEN
      RAISE EXCEPTION 'Cannot remove package %: %',a_code,blocked;
    END IF;
  END LOOP;
  EXECUTE format('DROP SCHEMA %I RESTRICT',a_code);
END $$;
