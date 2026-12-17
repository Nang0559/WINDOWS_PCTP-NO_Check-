/*
  SyncData staging foundation.
  Apply in FVN_PCTP. No source or target inventory data is modified.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 65001, N'Run this script only in FVN_PCTP.', 1;
GO
IF SCHEMA_ID(N'SyncData') IS NULL EXEC(N'CREATE SCHEMA SyncData AUTHORIZATION dbo;');
GO
IF OBJECT_ID(N'SyncData.Run', N'U') IS NULL
BEGIN
    CREATE TABLE SyncData.Run
    (
        RunId uniqueidentifier NOT NULL CONSTRAINT PK_SyncData_Run PRIMARY KEY,
        SourceDatabase sysname NOT NULL,
        TargetDatabase sysname NOT NULL,
        SiteCode nvarchar(30) NOT NULL,
        WarehouseCode nvarchar(50) NOT NULL,
        RackName nvarchar(50) NOT NULL,
        RunMode varchar(20) NOT NULL,
        RunStatus varchar(20) NOT NULL,
        CutoverAt datetime2(0) NULL,
        StartedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_SyncData_Run_Started DEFAULT SYSUTCDATETIME(),
        CompletedAtUtc datetime2(3) NULL,
        StartedBy sysname NOT NULL CONSTRAINT DF_SyncData_Run_User DEFAULT ORIGINAL_LOGIN(),
        Notes nvarchar(1000) NULL,
        CONSTRAINT CK_SyncData_Run_Mode CHECK (RunMode IN ('PREVIEW','STAGE')),
        CONSTRAINT CK_SyncData_Run_Status CHECK (RunStatus IN ('STARTED','STAGED','VALIDATED','REJECTED','APPLIED','FAILED'))
    );
END;
GO
IF OBJECT_ID(N'SyncData.SourceRow', N'U') IS NULL
BEGIN
    CREATE TABLE SyncData.SourceRow
    (
        SourceRowId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_SyncData_SourceRow PRIMARY KEY,
        RunId uniqueidentifier NOT NULL,
        SourceDatabase sysname NOT NULL,
        SourceSchema sysname NOT NULL,
        SourceTable sysname NOT NULL,
        SourceKey nvarchar(500) NOT NULL,
        PayloadJson nvarchar(max) NOT NULL,
        PayloadHash varbinary(32) NOT NULL,
        ExtractedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_SyncData_SourceRow_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT FK_SyncData_SourceRow_Run FOREIGN KEY (RunId) REFERENCES SyncData.Run(RunId),
        CONSTRAINT CK_SyncData_SourceRow_Json CHECK (ISJSON(PayloadJson) = 1),
        CONSTRAINT UQ_SyncData_SourceRow UNIQUE (RunId, SourceSchema, SourceTable, SourceKey)
    );
    CREATE INDEX IX_SyncData_SourceRow_Table ON SyncData.SourceRow(RunId, SourceTable);
END;
GO
IF OBJECT_ID(N'SyncData.Reject', N'U') IS NULL
BEGIN
    CREATE TABLE SyncData.Reject
    (
        RejectId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_SyncData_Reject PRIMARY KEY,
        RunId uniqueidentifier NOT NULL,
        SourceSchema sysname NULL,
        SourceTable sysname NULL,
        SourceKey nvarchar(500) NULL,
        RejectCode varchar(60) NOT NULL,
        RejectDetail nvarchar(2000) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_SyncData_Reject_At DEFAULT SYSUTCDATETIME(),
        ResolvedAtUtc datetime2(3) NULL,
        ResolvedBy sysname NULL,
        ResolutionNote nvarchar(1000) NULL,
        CONSTRAINT FK_SyncData_Reject_Run FOREIGN KEY (RunId) REFERENCES SyncData.Run(RunId)
    );
    CREATE INDEX IX_SyncData_Reject_Open ON SyncData.Reject(RunId, ResolvedAtUtc, RejectCode);
END;
GO
IF OBJECT_ID(N'SyncData.PartMap', N'U') IS NULL
BEGIN
    CREATE TABLE SyncData.PartMap
    (
        SiteCode nvarchar(30) NOT NULL,
        LegacyPartCode nvarchar(100) NOT NULL,
        TargetPartNo nvarchar(100) NOT NULL,
        MappingMethod varchar(30) NOT NULL,
        Approved bit NOT NULL CONSTRAINT DF_SyncData_PartMap_Approved DEFAULT(0),
        ApprovedBy sysname NULL,
        ApprovedAtUtc datetime2(3) NULL,
        Note nvarchar(1000) NULL,
        CONSTRAINT PK_SyncData_PartMap PRIMARY KEY(SiteCode, LegacyPartCode),
        CONSTRAINT CK_SyncData_PartMap_Method CHECK(MappingMethod IN ('EXACT_PART','MANUAL','LEGACY_ITEMID5'))
    );
END;
GO
IF OBJECT_ID(N'SyncData.LotMap', N'U') IS NULL
BEGIN
    CREATE TABLE SyncData.LotMap
    (
        SiteCode nvarchar(30) NOT NULL,
        LegacyPartCode nvarchar(100) NOT NULL,
        LegacyLotNo nvarchar(200) NOT NULL,
        TargetPartNo nvarchar(100) NULL,
        TargetLotNo nvarchar(200) NULL,
        MappingStatus varchar(20) NOT NULL CONSTRAINT DF_SyncData_LotMap_Status DEFAULT('PENDING'),
        Approved bit NOT NULL CONSTRAINT DF_SyncData_LotMap_Approved DEFAULT(0),
        ApprovedBy sysname NULL,
        ApprovedAtUtc datetime2(3) NULL,
        CONSTRAINT PK_SyncData_LotMap PRIMARY KEY(SiteCode, LegacyPartCode, LegacyLotNo),
        CONSTRAINT CK_SyncData_LotMap_Status CHECK(MappingStatus IN ('PENDING','READY','AMBIGUOUS','REJECTED'))
    );
END;
GO
PRINT N'SyncData staging foundation is ready.';
GO
