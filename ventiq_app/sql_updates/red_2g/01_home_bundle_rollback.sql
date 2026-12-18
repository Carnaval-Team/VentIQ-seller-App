-- Rollback de 01_home_bundle.sql
--
-- Seguro de ejecutar en cualquier momento: la función es aditiva y el cliente
-- cae a las RPC actuales cuando no existe (`esRpcNoDisponible`).
drop function if exists public.get_home_bundle_tpv_v1(
    bigint, bigint, bigint, bigint[], text, boolean, integer, bigint
);

-- Firma anterior (7 parámetros), por si el rollback corre en un entorno donde
-- la primera versión llegó a aplicarse.
drop function if exists public.get_home_bundle_tpv_v1(
    bigint, bigint, bigint, text, boolean, integer, bigint
);
