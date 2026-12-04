# Despliegue sin datos de demostración (TD-101)

El laboratorio y la CI siembran personas, cuentas y datos académicos de ejemplo. Fuera del laboratorio esas filas no deben
existir: serían cuentas conocidas en una base real.

## Qué omite

`deploy_schema.ps1 -SinDatosDemostracion` (o la variable `DEPLOY_SIN_DATOS_DEMOSTRACION=true`) omite tres semillas:

| Semilla | Contenido |
| :--- | :--- |
| `12_usuarios_roles.sql` | Personas semilla (decano, coordinador, docente, estudiantes y dos administradores) y sus roles. |
| `13_academico_asignaturas.sql` | Facultades, programas, planes y asignaturas de ejemplo. |
| `14_grupos_sesiones.sql` | Período, grupos, matrículas y sesiones de ejemplo. |

Se siguen aplicando todas las demás: catálogos, parámetros, mensajes e infraestructura institucional (`11_institucion_infraestructura.sql`).
Los rellenos que dependen de los datos de ejemplo (`25_...`, `36_...`, `57_...`) son idempotentes y no hacen nada sin ellos.

## Pasos

1. Desplegar el esquema sin datos de demostración:

   ```powershell
   .\deploy_schema.ps1 -ContainerName <contenedor> -SinDatosDemostracion
   ```

2. Crear el primer administrador institucional (una sola vez) con `scripts/produccion/crear_administrador_inicial.sql`; el
   encabezado del script trae el comando `sqlcmd` con sus variables. Es idempotente y aborta si el correo es de otra persona.
3. Crear la cuenta de acceso del administrador y su rol `ADMINISTRADOR` en el proveedor de identidad (Security Baseline).
4. Desde la aplicación, el administrador crea decanos, coordinadores, programas y el resto de la estructura.

## Verificación

```sql
SELECT (SELECT COUNT(*) FROM dbo.Usuario) AS usuarios, (SELECT COUNT(*) FROM dbo.Grupo) AS grupos;
```

Tras el paso 1 ambos valen 0; tras el paso 2, `usuarios` vale 1.
