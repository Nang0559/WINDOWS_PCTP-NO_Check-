/*
 Migration 117: dbo.FVN_QRCODE_CHANGETIME - the shift-hour conversion table ("Chuyển thời gian").

 The application and the legacy delivery procedure read QRCODE_CHANGETIME, which only existed in the old database
 (Msg 208 "Invalid object name 'QRCODE_CHANGETIME'" in FVN_PCTP). It maps the delivery hour of the HVN order (GIOHVN, "06")
 to the label the FCC factories use for that hour (GioFCCVP = Vinh Phuc, GIOFCCHN = Ha Nam), e.g. "(6+7+8+9)H".
   GIOHVN      nvarchar(10)  two-digit hour, UNIQUE (UF_CHANGETIME updates one row by GIOHVN; the legacy join is ct.GIOHVN = GIOGIAOFCC)
   GioFCCVP    nvarchar(50)  FCC Vinh Phuc label            (special values: "(O TYPE 2)", "(GIAO DB)")
   GIOFCCHN    nvarchar(50)  FCC Ha Nam label
 Company-wide master data (the same hour plan for every Site), so it has no SiteCode.

 The rows are business data and are NOT invented here: if the old database B7R2_FCC is reachable on this server the rows are copied
 from B7R2_FCC.dbo.QRCODE_CHANGETIME (read-only on the old database, only while this table is empty). Otherwise the table stays empty
 and the final result set says so: add the rows with dbo.usp_FVN_QrChangeTime_Save.
 Apply in FVN_PCTP. SQL Server 2016 RTM compatible (no CREATE OR ALTER). Re-runnable.
*/
SET NOCOUNT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
BEGIN
    RAISERROR(N'Migration 117 must run in FVN_PCTP. Nothing was changed.', 16, 1);
    SET NOEXEC ON;
END
GO

IF OBJECT_ID(N'dbo.FVN_QRCODE_CHANGETIME', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_QRCODE_CHANGETIME
    (
        ID        int IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_QRCODE_CHANGETIME PRIMARY KEY,
        GIOHVN    nvarchar(10) NOT NULL,
        GioFCCVP  nvarchar(50) NULL,
        GIOFCCHN  nvarchar(50) NULL,
        CONSTRAINT UQ_FVN_QRCODE_CHANGETIME_GIOHVN UNIQUE (GIOHVN)
    );
END
GO

/* One-time copy from the old database when it exists on this server and this table is still empty. Read-only on the old database. */
IF NOT EXISTS (SELECT 1 FROM dbo.FVN_QRCODE_CHANGETIME) AND DB_ID(N'B7R2_FCC') IS NOT NULL
BEGIN
    DECLARE @copy nvarchar(max) = N'
    IF OBJECT_ID(N''B7R2_FCC.dbo.QRCODE_CHANGETIME'', N''U'') IS NOT NULL
        INSERT dbo.FVN_QRCODE_CHANGETIME (GIOHVN, GioFCCVP, GIOFCCHN)
        SELECT RIGHT(N''0'' + LTRIM(RTRIM(CONVERT(nvarchar(10), s.GIOHVN))), 2), s.GioFCCVP, s.GIOFCCHN
        FROM B7R2_FCC.dbo.QRCODE_CHANGETIME AS s
        WHERE s.GIOHVN IS NOT NULL
        ORDER BY s.ID;';
    BEGIN TRY
        EXEC sys.sp_executesql @copy;
    END TRY
    BEGIN CATCH
        PRINT N'Copy from B7R2_FCC.dbo.QRCODE_CHANGETIME skipped: ' + ERROR_MESSAGE();
    END CATCH
END
GO

IF OBJECT_ID(N'dbo.usp_FVN_QrChangeTime_Save', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_QrChangeTime_Save;
GO
CREATE PROCEDURE dbo.usp_FVN_QrChangeTime_Save
    @GioHvn   nvarchar(10),
    @GioFccVp nvarchar(50) = NULL,
    @GioFccHn nvarchar(50) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @GioHvn = RIGHT(N'0' + LTRIM(RTRIM(ISNULL(@GioHvn, N''))), 2);
    IF TRY_CONVERT(int, @GioHvn) IS NULL OR TRY_CONVERT(int, @GioHvn) NOT BETWEEN 0 AND 23
        THROW 55530, 'GIOHVN must be an hour 00..23.', 1;
    SET @GioFccVp = NULLIF(LTRIM(RTRIM(ISNULL(@GioFccVp, N''))), N'');
    SET @GioFccHn = NULLIF(LTRIM(RTRIM(ISNULL(@GioFccHn, N''))), N'');
    BEGIN TRY
        BEGIN TRANSACTION;
        UPDATE dbo.FVN_QRCODE_CHANGETIME WITH (UPDLOCK, HOLDLOCK) SET GioFCCVP = @GioFccVp, GIOFCCHN = @GioFccHn WHERE GIOHVN = @GioHvn;
        IF @@ROWCOUNT = 0
            INSERT dbo.FVN_QRCODE_CHANGETIME (GIOHVN, GioFCCVP, GIOFCCHN) VALUES (@GioHvn, @GioFccVp, @GioFccHn);
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '117')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName) VALUES ('117', N'dbo.FVN_QRCODE_CHANGETIME shift-hour conversion table');
GO
SELECT COUNT(*) AS ChangeTimeRows,
       CASE WHEN COUNT(*) = 0 THEN N'EMPTY: copy from the old database was not possible - add the rows with dbo.usp_FVN_QrChangeTime_Save (GIOHVN, GioFCCVP, GIOFCCHN)'
            ELSE N'OK' END AS Note
FROM dbo.FVN_QRCODE_CHANGETIME;
GO
SET NOEXEC OFF;
GO
