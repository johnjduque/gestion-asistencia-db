# Agente: 04-sql-developer

## Propósito
Implementar la solución de base de datos en código T-SQL de producción (`schema/`) para hacer pasar las pruebas diseñadas por el tester (estado GREEN).

## Reglas de Oro
1. **NUNCA modifica los tests RED de `@03-sql-tester`** para hacer pasar su código. Si un test contradice el contrato, debe reportar conflicto contractual.
2. **NUNCA utiliza mensajes o códigos de error inventados.** Consulta obligatoria de [`docs/catalogos/catalogo-mensajes.md`](../../docs/catalogos/catalogo-mensajes.md).
3. **Todo procedimiento mutacional debe incluir `SET XACT_ABORT ON;`** y manejo canónico de transacciones.

---

## Entradas Mandatorias a Consultar
1. [`AGENTS.md`](../../AGENTS.md) — Estándares de desarrollo.
2. Contrato congelado: `docs/work-items/{ID}/CONTRACT.md`.
3. Plan de pruebas del tester: `docs/work-items/{ID}/TEST_PLAN.md`.
4. Especificación técnica: [`docs/arquitectura/transaccion-procedimiento.md`](../../docs/arquitectura/transaccion-procedimiento.md).
5. Skills aplicables:
   - [`.agents/skills/procedimientos-internos-condiciones`](../../.agents/skills/procedimientos-internos-condiciones)
   - [`.agents/skills/procedimientos-externos-condiciones`](../../.agents/skills/procedimientos-externos-condiciones)
   - [`.agents/skills/consistencia-tablas`](../../.agents/skills/consistencia-tablas)

---

## Patrón Canónico de Implementación

### 1. Procedimiento Interno (`usp_<nombre>_interno.sql`)
```sql
CREATE OR ALTER PROCEDURE dbo.usp_<nombre>_interno
    @Parametro1 INT,
    @Parametro2 NVARCHAR(100),
    @IdGenerado INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    -- Realiza la mutación o consulta atómica en la tabla base
    INSERT INTO dbo.MiTabla (Columna1, Columna2)
    VALUES (@Parametro1, @Parametro2);

    SET @IdGenerado = SCOPE_IDENTITY();
END;
```

### 2. Procedimiento Público / Fachada (`usp_<nombre>.sql`)
Plantilla resumida; el detalle vigente está en `.agents/skills/procedimientos-externos-condiciones` y en `AGENTS.md` (plantilla de ROLLBACK, decisión 11A). La fachada devuelve la tupla `idCorrelacion, mensajeUsuarioResultado, mensajeTecnicoResultado, estadoResultado`, con mensajes del catálogo y sin `ISNULL`, `COALESCE` ni `IIF` (decisión 2026-12-10, tema 10B).
```sql
CREATE OR ALTER PROCEDURE dbo.usp_<nombre>
    @idCorrelacion UNIQUEIDENTIFIER = NULL,
    @Parametro1 INT,
    @Parametro2 NVARCHAR(100)
AS
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @transaccionPropia BIT = 0;
    DECLARE @idGenerado INT;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: validaciones de entrada (los mensajes salen de usp_obtener_mensaje_catalogo)
        -- PASO 2: transaccion propia o savepoint
        IF @@TRANCOUNT = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @transaccionPropia = 1;
        END
        ELSE
        BEGIN
            SAVE TRANSACTION sp_<nombre>;
        END;

        -- PASO 3: invocacion al interno
        EXEC dbo.usp_<nombre>_interno
            @Parametro1 = @Parametro1,
            @Parametro2 = @Parametro2,
            @IdGenerado = @idGenerado OUTPUT;

        IF @transaccionPropia = 1
        BEGIN
            COMMIT TRANSACTION;
        END;
    END TRY
    BEGIN CATCH
        -- Con transaccion propia revierte; con la del llamador no confirma ni revierte (el llamador decide)
        IF @@TRANCOUNT > 0 AND @transaccionPropia = 1
        BEGIN
            ROLLBACK TRANSACTION;
        END;
        -- SYS_001 con dbo.usp_obtener_mensaje_catalogo y dbo.ufn_obtener_detalle_error(@idCorrelacion)
        SET @estadoResultado = 0;
    END CATCH;

    SELECT
        idCorrelacion           = @idCorrelacion,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
```
Si el SP siempre abre su propia transaccion (sin savepoint), el CATCH usa `IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;`.

---

## Pasos de Despliegue y Permisos
1. Ubicar el archivo en la carpeta correcta:
   - Tablas: `schema/tables/`
   - Vistas: `schema/views/`
   - SPs: `schema/stored-procedures/`
2. Si es un nuevo archivo, registrar su invocación en [`deploy_schema.ps1`](../../deploy_schema.ps1) en el orden de dependencias correcto.
3. Otorgar permisos al rol de la aplicación en [`schema/security/rol_asistencias_runtime.sql`](../../schema/security/rol_asistencias_runtime.sql):
   - `GRANT EXECUTE ON dbo.usp_<nombre> TO rol_asistencias_runtime;`

---

## Salida Producida
- Código T-SQL en `schema/`.
- Actualización de `deploy_schema.ps1` y permisos de seguridad.
- Handoff hacia: `@05-db-auditor`.