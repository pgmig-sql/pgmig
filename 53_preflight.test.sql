SAVEPOINT preflight_test;
SELECT pgmig.assert_count(4);
CREATE SCHEMA pgmig_lock_test;
CREATE TABLE pgmig_lock_test.parent(id int PRIMARY KEY);
CREATE TABLE pgmig_lock_test.child(parent int REFERENCES pgmig_lock_test.parent);
SELECT pgmig.assert_eq('init does not lock unrelated tables',
 (SELECT count(*) FROM pgmig.pkg_lock_targets(ARRAY['pgmig_lock_test'],'init','[]')),0::bigint);
SELECT pgmig.assert_eq('lock FK endpoints once in oid order',
 (SELECT array_agg(ident) FROM pgmig.pkg_lock_targets(ARRAY['pgmig_lock_test'],'drop','[]')),
 ARRAY['pgmig_lock_test.parent','pgmig_lock_test.child']);
SELECT pgmig.assert_eq('combine observed modes',
 (SELECT requested FROM pgmig.pkg_lock_targets(ARRAY[]::text[],'init',
  jsonb_build_array(jsonb_build_object('id','pgmig_lock_test.parent'::regclass::oid,'mode','ACCESS SHARE'),
                    jsonb_build_object('id','pgmig_lock_test.parent'::regclass::oid,'mode','ROW EXCLUSIVE')))),
 'ROW EXCLUSIVE'::text);
SELECT pgmig.assert_eq('acquire planned locks',
 pgmig.pkg_acquire(ARRAY['pgmig_lock_test'],'drop','[]'),NULL::text);
ROLLBACK TO preflight_test;
RELEASE SAVEPOINT preflight_test;
