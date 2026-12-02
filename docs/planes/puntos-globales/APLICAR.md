# Aplicar las migraciones del programa de puntos

Guía corta para producción. El plan completo está en [PLAN.md](PLAN.md).

## Antes de tocar nada

1. **Confirma el proyecto.** Todos los apps apuntan a dos proyectos Supabase:
   `qhprswhhfasrikhawjoz` (main) y `vsieeihstajlrdvpuooh` (newa).

   > **Verificado el 2026-12-01:** el MCP `supabase-debug` apunta al cluster
   > **`main`** (`select current_setting('cluster_name')` → `main`; 12 tiendas,
   > 20 usuarios, 3 superadmins). No es un proyecto de juguete aparte: es main.
   > Por eso la fase 1 se diseñó 100% aditiva y solo se aplica DDL de un schema
   > nuevo. Cualquier fase que reescriba datos existentes (la 7) exige backup
   > explícito y ventana de mantenimiento.
2. **Backup lógico** de lo que se va a tocar (son tablas nuevas, pero el paso 6 de la
   fase 7 repunta funciones de Flow):
   ```sql
   pg_dump --schema-only -n flow -n public > antes_puntos.sql
   ```
3. **Comprueba dependencias**: `pg_cron` y `pgcrypto` instalados, y
   `public.fn_is_superadmin_full_access()` existente. Si falta el segundo, ninguna
   política de escritura del superadmin funcionará.

## Estado de aplicación

| Paso | Archivo | Estado | Fecha |
|---|---|---|---|
| 1 | `01_nucleo.sql` | **aplicado** en `main` | 2026-12-01 |
| 2 | `02_rpc_wallet_reclamo.sql` | **aplicado** en `main` | 2026-12-01 |
| 3 | `03_rpc_config_admin.sql` | **aplicado** en `main` | 2026-12-01 |
| 4 | `08_public_api.sql` | **aplicado** en `main` | 2026-12-01 |
| 5 | `05_vencimientos_cron.sql` | **aplicado** en `main` (job `pts_vencimientos` activo) | 2026-12-01 |
| 6 | `09_rpc_tpv.sql` | **aplicado** en `main` | 2026-12-01 |
| 7 | `10_catalogo_canje.sql` | **aplicado** en `main` | 2026-12-01 |
| 8 | `04_rpc_canje.sql` | **aplicado** en `main` | 2026-12-01 |
| 9 | `11_trazabilidad_superadmin.sql` | **aplicado** en `main` | 2026-12-01 |
| 10 | `06_migracion_flow.sql` | **aplicado** en `main` | 2026-12-02 |

> **El paso 10 es el único que reescribe funciones vivas** (`flow.fn_saldo_puntos`,
> `flow._acreditar_puntos_agenda`, `flow.cliente_mi_fidelidad`). Antes de
> aplicarlo en producción, guarda sus cuerpos y corre `07_verificacion.sql`
> bloque 7 (paridad): las tres columnas deben salir en `true`.


## Orden de aplicación

Cada archivo es idempotente (`create ... if not exists`, `create or replace`,
`drop ... if exists` antes de crear políticas). Se puede re-ejecutar sin duplicar.

| Paso | Archivo | Fase | Qué instala | Reversible |
|---|---|---|---|---|
| 1 | `01_nucleo.sql` | 1 | schema `pts`, tablas, índices, RLS, `fn_saldo` | sí (drop schema, ver abajo) |
| 2 | `02_rpc_wallet_reclamo.sql` | 1 | `fn_mi_wallet`, `fn_reclamar`, `fn_puntos_de_venta` | sí |
| 3 | `03_rpc_config_admin.sql` | 1 | RPC de reglas, precios, config, ajustes, `fn_pasivo` | sí |
| 4 | `08_public_api.sql` | 1 | API pública `public.fn_pts_*` | sí |
| 5 | `05_vencimientos_cron.sql` | 1 | `fn_procesar_vencimientos` + job diario 03:00 | sí |
| 6 | `09_rpc_tpv.sql` | 3 | lectura de reglas/precios para el vendedor | sí |
| 7 | `10_catalogo_canje.sql` | 5 | catálogo de productos canjeables | sí |
| 8 | `04_rpc_canje.sql` | 5 | crear/confirmar/anular canje + cierra el bucle puntos→puntos | sí |
| 9 | `11_trazabilidad_superadmin.sql` | 6 | pasivo por tienda y por origen para el superadmin | sí |
| 10 | `06_migracion_flow.sql` | 7 | repunta Flow al libro global | **parcial** (ver abajo) |

> **Por qué existe el paso 4.** `pgrst.db_schemas` vale `public, channel_tv`, así
> que un schema nuevo no es alcanzable desde `supabase.rpc(...)`. El paso 4 publica
> fachadas `public.fn_pts_*` que delegan en `pts`. Si algún día se expone `pts` en
> el panel, las fachadas pueden quedar (no estorban) o borrarse.

Después de cada paso, corre `07_verificacion.sql` (solo lectura) y compara con lo
esperado en sus comentarios.

## Orden obligatorio respecto a los clientes

El servidor va **siempre antes** que la app:

1. Pasos 1-4 → luego publicar `ventiq_admin_app` (fase 2) y `ventiq_app` (fase 3).
2. Paso 5 → luego el cliente de canje en TPV y admin.
3. Paso 6 → solo cuando el reclamo global ya funciona en Flow y Muevete.

Una app nueva contra un servidor viejo falla con "function does not exist". El
servidor nuevo tolera apps viejas (todo es aditivo salvo el paso 6).

## Rollback

Los pasos 1-5 son aditivos: nada existente se reescribe.

```sql
-- Deshacer todo el programa (solo si NO hay reclamos ni movimientos en producción)
drop schema if exists pts cascade;
select cron.unschedule('pts_vencimientos');
```

El paso 6 **no** es aditivo: reescribe funciones de `flow`. Antes de aplicarlo, guarda
sus cuerpos:

```sql
select pg_get_functiondef('flow.cliente_mi_fidelidad()'::regprocedure);
select pg_get_functiondef('flow.fn_saldo_puntos(uuid)'::regprocedure);
select pg_get_functiondef('flow._acreditar_puntos_agenda(integer)'::regprocedure);
```

Su reversión es volver a pegar esos cuerpos (los originales están en
`inventtia_flow/docs/flow_schema/migraciones/31_fidelidad.sql` y `33_config_fidelidad.sql`).

## Comprobaciones después de aplicar

```sql
-- El libro y la config existen y son únicos
select * from pts.pts_config;                       -- 1 fila
select count(*) from pg_policies where schemaname = 'pts';

-- El saldo nunca puede ser negativo por un canje: pruébalo en transacción
begin;
  select pts.fn_saldo(auth.uid());
rollback;

-- El job de vencimientos quedó registrado
select jobname, schedule, active from cron.job where jobname = 'pts_vencimientos';

-- Pasivo del sistema (debe cuadrar con la suma del libro)
select pts.fn_pasivo(null);
```

## Errores típicos

- **`permission denied for schema pts`**: falta `grant usage on schema pts to
  authenticated`. Está en `01_nucleo.sql`; si se aplicó a mano, se perdió.
- **`42501` al leer movimientos**: Supabase concede `EXECUTE` por privilegios por
  defecto al crear funciones. Hay que revocar de `anon` **y** `authenticated`, no solo
  de `public` (trampa documentada en la migración 31 de Flow, líneas 541-551).
- **Tablas nuevas invisibles desde el cliente**: falta `notify pgrst, 'reload schema'`.
  Está al final de cada archivo.
- **`fn_reclamar` devuelve `pendiente` para siempre**: la venta no sincronizó. Es el
  comportamiento correcto; el cliente reintenta y el servidor resuelve al llegar la
  venta.
