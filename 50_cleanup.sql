CREATE OR REPLACE FUNCTION cleanup(a_with_pers BOOL DEFAULT FALSE)
RETURNS VOID LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  IF EXISTS (SELECT FROM pgmig.pkg) THEN
    RAISE EXCEPTION 'Remove packages via pgmig before cleaning up the core';
  END IF;
  IF a_with_pers THEN
    PERFORM pgmig.pkg_drop_schema('pers');
  END IF;
  PERFORM pgmig.pkg_drop_schema('pgmig');
END $$;
SELECT pgmig.comment('f', 'cleanup', 'Cleanup package');
