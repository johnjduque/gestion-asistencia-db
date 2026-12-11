-- TD-101 (cierre pre-pruebas, 2026-12-04): primer administrador institucional de una base desplegada SIN datos de
-- demostracion (deploy_schema.ps1 -SinDatosDemostracion). Lo ejecuta el DBA una sola vez con sqlcmd:
--
--   sqlcmd -S <servidor> -U <dba> -d gestionasistenciadb -b -i crear_administrador_inicial.sql ^
--     -v TIPO_DOCUMENTO="CC" NUMERO_DOCUMENTO="123456789" PRIMER_NOMBRE="Ana" SEGUNDO_NOMBRE="-" ^
--        PRIMER_APELLIDO="Perez" SEGUNDO_APELLIDO="-" CORREO="ana.perez@uco.edu.co" INSTITUCION="Universidad Catolica de Oriente"
--
-- sqlcmd no acepta variables vacias: sin segundo nombre o segundo apellido se pasa un guion ("-"), que se guarda vacio.
-- Crea la institucion si no existe (por nombre), la persona y su rol Administrador. Es idempotente: si la persona ya
-- existe (mismo tipo y numero de documento) solo le agrega el rol; si el correo pertenece a otra persona, aborta. La cuenta
-- de acceso (Security Baseline / Keycloak) y su rol ADMINISTRADOR se crean aparte en el proveedor de identidad.
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @tipo NVARCHAR(10) = N'$(TIPO_DOCUMENTO)';
DECLARE @numero NVARCHAR(4000) = dbo.ufn_normalizar_numero_identificacion(N'$(NUMERO_DOCUMENTO)');  -- TD-006: texto de 4 a 20 letras o digitos
DECLARE @correo NVARCHAR(100) = LOWER(TRIM(N'$(CORREO)'));
DECLARE @nombreInstitucion NVARCHAR(50) = TRIM(N'$(INSTITUCION)');
DECLARE @idTipo UNIQUEIDENTIFIER = (SELECT id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = @tipo);

IF @idTipo IS NULL OR dbo.ufn_validar_numero_identificacion(@numero) = 0 OR @correo NOT LIKE N'%_@_%._%' OR LEN(TRIM(N'$(PRIMER_NOMBRE)')) = 0
   OR LEN(TRIM(N'$(PRIMER_APELLIDO)')) = 0 OR LEN(@nombreInstitucion) = 0
    THROW 51000, 'Parametros invalidos: revise TIPO_DOCUMENTO, NUMERO_DOCUMENTO, CORREO, PRIMER_NOMBRE, PRIMER_APELLIDO e INSTITUCION.', 1;

BEGIN TRANSACTION;
    DECLARE @idInstitucion UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.Institucion WITH (UPDLOCK, HOLDLOCK) WHERE nombre = @nombreInstitucion);
    IF @idInstitucion IS NULL
    BEGIN
        SET @idInstitucion = NEWID();
        INSERT INTO dbo.Institucion (id, nombre, estado) VALUES (@idInstitucion, @nombreInstitucion, 1);
    END

    DECLARE @idUsuario UNIQUEIDENTIFIER = (SELECT id FROM dbo.Usuario WITH (UPDLOCK, HOLDLOCK)
                                           WHERE tipoIdIdentificacion = @idTipo AND numeroIdentificacion = @numero);
    IF EXISTS (SELECT 1 FROM dbo.Usuario WITH (UPDLOCK, HOLDLOCK) WHERE correo = @correo AND (@idUsuario IS NULL OR id <> @idUsuario))
        THROW 51001, 'El correo ya pertenece a otra persona.', 1;

    IF @idUsuario IS NULL
    BEGIN
        SET @idUsuario = NEWID();
        INSERT INTO dbo.Usuario (id, tipoIdIdentificacion, numeroIdentificacion, primerApellido, segundoApellido, primerNombre, segundoNombre,
                                 correo, correoConfirmado, estado)
        VALUES (@idUsuario, @idTipo, @numero, TRIM(N'$(PRIMER_APELLIDO)'), IIF(TRIM(N'$(SEGUNDO_APELLIDO)') = N'-', N'', TRIM(N'$(SEGUNDO_APELLIDO)')),
                TRIM(N'$(PRIMER_NOMBRE)'), IIF(TRIM(N'$(SEGUNDO_NOMBRE)') = N'-', N'', TRIM(N'$(SEGUNDO_NOMBRE)')), @correo, 1, 1);
    END

    IF NOT EXISTS (SELECT 1 FROM dbo.Administrador WHERE usuario = @idUsuario)
        INSERT INTO dbo.Administrador (id, usuario, institucion) VALUES (NEWID(), @idUsuario, @idInstitucion);
COMMIT TRANSACTION;

SELECT idUsuario = @idUsuario, idInstitucion = @idInstitucion, correo = @correo;
PRINT 'Administrador inicial listo. Falta crear su cuenta de acceso en el proveedor de identidad.';
