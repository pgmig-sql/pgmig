-- Hash schema metadata, never table data or planner statistics. A physical
-- clone preserves OIDs. Aggregate in a deterministic order, without running
-- user code or opening every application table to deparse expressions.
CREATE OR REPLACE FUNCTION pkg_schema_digest() RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
 WITH ns AS (
   SELECT * FROM pg_namespace WHERE nspname !~ '^pg_' AND nspname <> 'information_schema'
 ), rel AS (
   SELECT c.* FROM pg_class c JOIN ns ON ns.oid=c.relnamespace
 ), items AS (
   SELECT jsonb_build_array(current_database(),current_user,current_setting('server_version_num')) AS v
   UNION ALL SELECT to_jsonb(n) FROM ns n
   UNION ALL SELECT to_jsonb(r) - ARRAY['relpages','reltuples','relallvisible','relfrozenxid','relminmxid','relhasindex','relhasrules','relhastriggers','relfilenode'] FROM rel r
   UNION ALL SELECT to_jsonb(a) FROM pg_attribute a JOIN rel r ON a.attrelid=r.oid
   UNION ALL SELECT to_jsonb(a) FROM pg_attrdef a JOIN rel r ON a.adrelid=r.oid
   UNION ALL SELECT to_jsonb(i) FROM pg_index i JOIN rel r ON i.indrelid=r.oid
   UNION ALL SELECT to_jsonb(t) FROM pg_trigger t JOIN rel r ON t.tgrelid=r.oid
   UNION ALL SELECT to_jsonb(w) FROM pg_rewrite w JOIN rel r ON w.ev_class=r.oid
   UNION ALL SELECT to_jsonb(p) FROM pg_policy p JOIN rel r ON p.polrelid=r.oid
   UNION ALL SELECT to_jsonb(c) FROM pg_constraint c JOIN ns ON ns.oid=c.connamespace
   UNION ALL SELECT to_jsonb(p) FROM pg_proc p JOIN ns ON ns.oid=p.pronamespace
   UNION ALL SELECT to_jsonb(t) FROM pg_type t JOIN ns ON ns.oid=t.typnamespace
   UNION ALL SELECT to_jsonb(e) FROM pg_enum e JOIN pg_type t ON t.oid=e.enumtypid JOIN ns ON ns.oid=t.typnamespace
   UNION ALL SELECT jsonb_build_array(code,version,repo) FROM pgmig.pkg
   UNION ALL SELECT to_jsonb(d) FROM pgmig.pkg_required_by d
   UNION ALL SELECT to_jsonb(s) FROM pgmig.pkg_script_protected s
 ), hashes AS (
   SELECT encode(sha256(convert_to(v::text,'UTF8')),'hex') AS h FROM items
 )
 SELECT encode(sha256(convert_to(string_agg(h,'' ORDER BY h COLLATE "C"),'UTF8')),'hex') FROM hashes
$$;
