-- Revierte sql_updates/cxc_clientes_tpv.sql.

BEGIN;

DROP FUNCTION IF EXISTS public.fn_cxc_listar_clientes_tpv(bigint);

COMMIT;
