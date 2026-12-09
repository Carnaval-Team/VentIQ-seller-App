# Preflight de base de datos — plan vistas mock

Regla corta: **el MCP `supabase-debug` ejecuta contra el cluster `main`** (producción), no contra un
proyecto de pruebas. Comprobado el 2026-12-08:

```sql
select current_setting('cluster_name', true);  -- devuelve: main
```

Por tanto, cualquier `create`, `alter`, `drop`, `grant` o `revoke` lanzado desde ese MCP va a
producción. Este proyecto **no** tiene un `supabase-debug` separado accesible desde el MCP.

## Antes de aplicar cualquier DDL (fases 2 y 4)

1. **Confirmar cluster y destino**

   ```sql
   select current_setting('cluster_name', true) as cluster,
          current_database() as db,
          inet_server_addr()::text as host;
   ```

   Si `cluster` no es el esperado, parar. No adivinar por el nombre del MCP.

2. **Backup del objeto que se va a tocar.** Mínimo, backup de las tablas afectadas:

   ```sql
   create table if not exists public._bkp_<objeto>_<yyyymmdd> as
   select * from public.<objeto>;
   ```

   Para funciones: guardar el cuerpo actual (`pg_get_functiondef`) en
   `docs/planes/vistas-mock/rollback/<fn>_<yyyymmdd>.sql`.

3. **Ventana y aviso.** Aplicar fuera de horario de venta si la migración bloquea tablas
   (`alter table ... type`). El `alter` de `app_mkt_campanas.metricas` toma un `ACCESS EXCLUSIVE`
   breve; con 0 filas es instantáneo, pero confirmarlo con
   `select count(*) from app_mkt_campanas;` antes.

4. **Aplicar el archivo versionado, no SQL suelto.** El `.sql` del repo es la fuente de verdad;
   ejecutarlo por el MCP es solo el transporte. Si el archivo cambia después de aplicarlo, la BD y
   el repo divergen y el siguiente que lea el repo se equivoca.

5. **Verificar con el script de solo lectura** `ventiq_admin_app/lib/sql/verificar_rpc_finanzas.sql`
   y con los asserts de la fase correspondiente. Un `apply` sin verificación no está hecho.

6. **Rollback escrito al final del `.sql`**: `drop function if exists ...` y `drop table if exists
   ...` en orden inverso, más la restauración del cuerpo guardado.

## Qué NO hacer

- No aplicar DDL "para probar" y deshacerlo después en producción.
- No usar `apply_migration` para experimentos: cada ejecución deja historial y locks.
- No ejecutar `revoke`/`grant` sin haber comprobado antes `proacl` y quién consume la función
  (en el repo, `grep` de la RPC en `ventiq_admin_app`, `ventiq_app`, `ventiq_superadmin`,
  `inventtia_flow`, `inventtia_muevete`).
- No tocar `app_mkt_campanas.metricas` sin backup: la fase 2 cambia su tipo de `numeric` a `jsonb`.

## Consultas de apoyo

```sql
-- ¿Quién puede ejecutar esta función?
select p.oid::regprocedure as fn, coalesce(array_to_string(p.proacl, ' | '), '(default)') as acl
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = '<fn>';

-- ¿Es SECURITY DEFINER? (bypassa RLS del dueño)
select p.proname, p.prosecdef
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = '<fn>';

-- ¿Está versionada en el repo?
--   Get-ChildItem -Recurse -Include *.sql | Select-String '<fn>'
```
