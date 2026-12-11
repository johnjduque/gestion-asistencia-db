USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
-- E2E A2 (paquete Defectos): estado del coordinador tras reactivar (F-15/F-17), nombres con guion y apostrofo de extremo a extremo
-- por el SP de usuarios (F-08 / V2B-073), dias con tilde y retiro de la carga masiva por codigo (TD-077). Una transaccion revertida.
PRINT 'TEST START: test_e2e_a2_defectos';
GO

DECLARE @tipoId UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.uv_tipo_identificacion WHERE tipoIdentificacion = 'CC');
DECLARE @idFacultadF1 UNIQUEIDENTIFIER, @idDecanoF1 UNIQUEIDENTIFIER, @idUsuarioD1 UNIQUEIDENTIFIER, @idTipoPrograma UNIQUEIDENTIFIER;

SELECT TOP (1) @idFacultadF1 = p.idFacultad, @idDecanoF1 = f.idDecano, @idTipoPrograma = p.idTipoPrograma
FROM dbo.uv_programa p
INNER JOIN dbo.uv_facultad f ON f.id = p.idFacultad
INNER JOIN dbo.uv_decano d ON d.id = f.idDecano AND d.estaActivoDecano = 1
WHERE p.estaActivoPrograma = 1 AND f.estaActivaFacultad = 1
ORDER BY p.id;
SELECT @idUsuarioD1 = idUsuario FROM dbo.uv_decano_identidad WHERE id = @idDecanoF1;

IF @tipoId IS NULL THROW 58601, 'TEST FAILED: no existe fixture CC.', 1;
IF @idFacultadF1 IS NULL OR @idUsuarioD1 IS NULL THROW 58602, 'TEST FAILED: no existe una facultad activa con decano.', 1;

BEGIN TRANSACTION;
BEGIN TRY
    DECLARE @corr UNIQUEIDENTIFIER = NEWID();
    DECLARE @mu NVARCHAR(4000), @mt NVARCHAR(4000), @ok BIT;
    CREATE TABLE #crea (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT);
    CREATE TABLE #estado (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000),
                          estadoResultado BIT, idUsuario UNIQUEIDENTIFIER, personaSinRolesActivos BIT);
    CREATE TABLE #lista (id UNIQUEIDENTIFIER, idUsuario UNIQUEIDENTIFIER, numeroIdentificacion INT, nombreCompleto NVARCHAR(400), idPrograma UNIQUEIDENTIFIER,
                         nombrePrograma NVARCHAR(400), estaActivoCoordinador INT, primerNombre NVARCHAR(255), segundoNombre NVARCHAR(255), primerApellido NVARCHAR(255),
                         segundoApellido NVARCHAR(255), correo NVARCHAR(255), estaActivoRolCoordinador BIT, nombreFacultad NVARCHAR(400), totalDocentes INT, totalGrupos INT,
                         totalRegistros INT);

    -- A2-01 (F-15/F-17): un coordinador reactivado con su unico programa inactivo aparece ACTIVO en el listado del decano
    DECLARE @idC5 UNIQUEIDENTIFIER = NEWID(), @idC6 UNIQUEIDENTIFIER = NEWID();
    INSERT INTO #crea EXEC dbo.usp_crear_coordinador @idCoordinador = @idC5, @numeroIdentificacion = 916000005,
        @primerNombre = N'Coordd', @segundoNombre = N'Cinco', @primerApellido = N'Qaa', @segundoApellido = N'F1',
        @correo = N'coord.c5.a2f15@uco.edu.co', @idPrograma = NULL, @idFacultad = @idFacultadF1,
        @password = N'HashBackend_QaCoord1234567890', @idCorrelacion = @corr, @idUsuarioEjecutor = @idUsuarioD1;
    INSERT INTO #crea EXEC dbo.usp_crear_coordinador @idCoordinador = @idC6, @numeroIdentificacion = 916000006,
        @primerNombre = N'Coordd', @segundoNombre = N'Seis', @primerApellido = N'Qaa', @segundoApellido = N'F1',
        @correo = N'coord.c6.a2f15@uco.edu.co', @idPrograma = NULL, @idFacultad = @idFacultadF1,
        @password = N'HashBackend_QaCoord1234567890', @idCorrelacion = @corr, @idUsuarioEjecutor = @idUsuarioD1;
    IF (SELECT COUNT(*) FROM #crea WHERE estadoResultado = 1) <> 2 THROW 58603, 'TEST FAILED: fixture de coordinadores A2 no se creo.', 1;
    -- C5: un programa inactivo. C6: dos programas, el primero por nombre inactivo y el segundo activo.
    INSERT INTO dbo.Programa (id, facultad, tipoDePrograma, nombre, coordinador, estado) VALUES
        (NEWID(), @idFacultadF1, @idTipoPrograma, N'Programa Inactivo A2 C5', @idC5, 0),
        (NEWID(), @idFacultadF1, @idTipoPrograma, N'AAA Programa Inactivo A2 C6', @idC6, 0),
        (NEWID(), @idFacultadF1, @idTipoPrograma, N'ZZZ Programa Activo A2 C6', @idC6, 1);

    -- C5: desactivar y reactivar
    INSERT INTO #estado EXEC dbo.usp_cambiar_estado_coordinador @idCoordinador = @idC5, @estaActivo = 0, @idFacultad = @idFacultadF1, @idCorrelacion = @corr, @idUsuarioEjecutor = @idUsuarioD1;
    IF NOT EXISTS (SELECT 1 FROM #estado WHERE estadoResultado = 1) THROW 58604, 'TEST FAILED A2-01: no se pudo desactivar a C5 (programa inactivo).', 1;
    INSERT INTO #lista EXEC dbo.usp_consultar_coordinadores_facultad_paginado @idUsuarioEjecutor = @idUsuarioD1, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50, @busqueda = N'a2f15';
    IF NOT EXISTS (SELECT 1 FROM #lista WHERE id = @idC5 AND estaActivoCoordinador = 0 AND estaActivoRolCoordinador = 0)
        THROW 58605, 'TEST FAILED A2-01: un coordinador desactivado debe verse INACTIVO.', 1;
    DELETE FROM #estado; DELETE FROM #lista;
    INSERT INTO #estado EXEC dbo.usp_cambiar_estado_coordinador @idCoordinador = @idC5, @estaActivo = 1, @idFacultad = @idFacultadF1, @idCorrelacion = @corr, @idUsuarioEjecutor = @idUsuarioD1;
    IF NOT EXISTS (SELECT 1 FROM #estado WHERE estadoResultado = 1) THROW 58606, 'TEST FAILED A2-01: no se pudo reactivar a C5.', 1;
    INSERT INTO #lista EXEC dbo.usp_consultar_coordinadores_facultad_paginado @idUsuarioEjecutor = @idUsuarioD1, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50, @busqueda = N'a2f15';
    IF NOT EXISTS (SELECT 1 FROM #lista WHERE id = @idC5 AND estaActivoCoordinador = 1 AND estaActivoRolCoordinador = 1)
        THROW 58607, 'TEST FAILED A2-01: el coordinador reactivado debe verse ACTIVO aunque su programa siga inactivo.', 1;
    DELETE FROM #lista;
    INSERT INTO #lista EXEC dbo.usp_consultar_coordinadores_facultad_paginado @idUsuarioEjecutor = @idUsuarioD1, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50, @busqueda = N'a2f15', @estaActivo = 1;
    IF NOT EXISTS (SELECT 1 FROM #lista WHERE id = @idC5) THROW 58608, 'TEST FAILED A2-01: el filtro estaActivo=1 debe incluir al coordinador reactivado.', 1;
    PRINT 'TEST_PASS:E2EA2_01_COORDINADOR_REACTIVADO_ACTIVO';

    -- A2-02: el estado no depende de cual programa sale primero por nombre (C6 tiene uno inactivo antes de uno activo)
    DELETE FROM #lista;
    INSERT INTO #lista EXEC dbo.usp_consultar_coordinadores_facultad_paginado @idUsuarioEjecutor = @idUsuarioD1, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50, @busqueda = N'a2f15';
    IF NOT EXISTS (SELECT 1 FROM #lista WHERE id = @idC6 AND estaActivoCoordinador = 1 AND estaActivoRolCoordinador = 1)
        THROW 58609, 'TEST FAILED A2-02: el estado del coordinador con dos programas no debe depender del primero por nombre.', 1;
    IF (SELECT COUNT(*) FROM #lista WHERE id IN (@idC5, @idC6)) <> 2 THROW 58610, 'TEST FAILED A2-02: el listado debe traer una fila por coordinador.', 1;
    PRINT 'TEST_PASS:E2EA2_02_ESTADO_NO_DEPENDE_DEL_PROGRAMA';

    -- A2-03 (F-08 / V2B-073): nombres con guion y apostrofo atraviesan el SP de usuarios (Maria-Jose, O'Neil, De la Cruz-Pena)
    DECLARE @n1 NVARCHAR(100) = N'Mar' + NCHAR(237) + N'a-Jos' + NCHAR(233);
    DECLARE @a1 NVARCHAR(100) = N'O''Neil';
    DECLARE @a2 NVARCHAR(100) = N'De la Cruz-Pe' + NCHAR(241) + N'a';
    DECLARE @n2 NVARCHAR(100) = N'O' + NCHAR(8217) + N'Hara';
    EXEC dbo.usp_sincronizar_usuario_interno @idTipoIdIdentificacion = @tipoId, @numeroIdentificacion = 916000010,
        @primerApellido = @a1, @segundoApellido = @a2, @primerNombre = @n1, @segundoNombre = @n2,
        @correo = N'nombres.a2.f08@uco.edu.co', @password = N'HashBackend_QaCoord1234567890', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
    IF @ok <> 1 THROW 58611, 'TEST FAILED A2-03: el SP de usuarios rechazo un nombre con guion o apostrofo.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.uv_usuario WHERE correo = N'nombres.a2.f08@uco.edu.co' AND numeroIdentificacion = 916000010)
        THROW 58612, 'TEST FAILED A2-03: el usuario con nombres compuestos no quedo guardado.', 1;
    EXEC dbo.usp_sincronizar_usuario_interno @idTipoIdIdentificacion = @tipoId, @numeroIdentificacion = 916000011,
        @primerApellido = N'Perez', @segundoApellido = N'', @primerNombre = N'-Ana', @segundoNombre = N'',
        @correo = N'nombres.a2.mal@uco.edu.co', @password = N'HashBackend_QaCoord1234567890', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
    IF @ok <> 0 OR EXISTS (SELECT 1 FROM dbo.uv_usuario WHERE correo = N'nombres.a2.mal@uco.edu.co')
        THROW 58613, 'TEST FAILED A2-03: un nombre con guion al inicio debe seguir rechazandose.', 1;
    PRINT 'TEST_PASS:E2EA2_03_NOMBRES_COMPUESTOS_POR_EL_SP_DE_USUARIOS';

    -- A2-04: los siete dias con nombre propio en espanol (con tilde) y sin la carga masiva por codigo de programa/facultad (TD-077, DEC-074)
    IF EXISTS (SELECT 1 FROM dbo.Dia WHERE codigo = 'MI' AND nombre <> N'Mi' + NCHAR(233) + N'rcoles' COLLATE Latin1_General_100_CS_AS)
       OR EXISTS (SELECT 1 FROM dbo.Dia WHERE codigo = 'SA' AND nombre <> N'S' + NCHAR(225) + N'bado' COLLATE Latin1_General_100_CS_AS)
       OR (SELECT COUNT(*) FROM dbo.Dia) <> 7
        THROW 58614, 'TEST FAILED A2-04: Miercoles y Sabado deben llevar tilde en los siete dias.', 1;
    IF OBJECT_ID(N'dbo.usp_validar_carga_masiva_usuarios', N'P') IS NOT NULL OR OBJECT_ID(N'dbo.JerarquiaAltaUsuario', N'U') IS NOT NULL
        THROW 58615, 'TEST FAILED A2-04: la carga masiva por codigo (TD-077) se retiro con DEC-074 y no debe existir.', 1;
    PRINT 'TEST_PASS:E2EA2_04_DIAS_CON_TILDE_Y_SIN_CARGA_MASIVA';

    DROP TABLE #crea; DROP TABLE #estado; DROP TABLE #lista;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msg2 NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' [', ERROR_PROCEDURE(), N':', ERROR_LINE(), N']');
    THROW 58629, @msg2, 1;
END CATCH
ROLLBACK TRANSACTION;
IF EXISTS (SELECT 1 FROM dbo.uv_usuario WHERE correo LIKE N'%a2f15@uco.edu.co' OR correo LIKE N'nombres.a2.%')
    THROW 58630, 'TEST FAILED: el paquete A2 dejo datos permanentes.', 1;
IF @@TRANCOUNT <> 0 THROW 58631, 'TEST FAILED: el paquete A2 dejo una transaccion abierta.', 1;
PRINT 'TEST_PASS:E2EA2_TRANCOUNT_ZERO';
PRINT 'TEST END: test_e2e_a2_defectos';
GO
