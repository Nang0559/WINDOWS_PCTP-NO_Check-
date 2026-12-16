/*
 Migration 341: centralized backlog for unanswered PCTP AI questions.
 SQL Server 2016 RTM / compatibility level 130.
 - Records only questions that could not be handled by a known tool/provider.
 - Deduplicates by normalized question; preserves first sample and occurrence count.
 - Does not execute model-generated SQL and does not modify inventory/business data.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64100,N'Migration 341 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 64101,N'Thiếu MES.FVN_SchemaMigration; cần chạy migration framework và migration 013.',1;
GO
IF OBJECT_ID(N'MES.FVN_AiUnansweredQuestion',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_AiUnansweredQuestion
    (
        QuestionKey binary(32) NOT NULL,
        NormalizedQuestion nvarchar(1000) NOT NULL,
        SampleQuestion nvarchar(2000) NOT NULL,
        SiteCode nvarchar(30) NULL,
        AskedBy nvarchar(128) NULL,
        SourceCode varchar(40) NOT NULL,
        OccurrenceCount int NOT NULL CONSTRAINT DF_FVN_AiUnansweredQuestion_Count DEFAULT(1),
        FirstSeenAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_AiUnansweredQuestion_First DEFAULT(SYSUTCDATETIME()),
        LastSeenAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_AiUnansweredQuestion_Last DEFAULT(SYSUTCDATETIME()),
        LastError nvarchar(1000) NULL,
        Status varchar(16) NOT NULL CONSTRAINT DF_FVN_AiUnansweredQuestion_Status DEFAULT('OPEN'),
        ReviewedBy nvarchar(128) NULL,
        ReviewedAtUtc datetime2(3) NULL,
        ApprovedAnswer nvarchar(max) NULL,
        CONSTRAINT PK_FVN_AiUnansweredQuestion PRIMARY KEY(QuestionKey),
        CONSTRAINT CK_FVN_AiUnansweredQuestion_Status CHECK(Status IN('OPEN','APPROVED','REJECTED','DEFERRED'))
    );
    CREATE INDEX IX_FVN_AiUnansweredQuestion_Queue
        ON MES.FVN_AiUnansweredQuestion(Status,LastSeenAtUtc DESC)
        INCLUDE(OccurrenceCount,SiteCode,SourceCode);
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_AI_UnansweredQuestion_Record',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_Record AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_Record
    @NormalizedQuestion nvarchar(1000),
    @SampleQuestion nvarchar(2000),
    @SiteCode nvarchar(30)=NULL,
    @AskedBy nvarchar(128)=NULL,
    @SourceCode varchar(40),
    @LastError nvarchar(1000)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @NormalizedQuestion=LTRIM(RTRIM(ISNULL(@NormalizedQuestion,N'')));
    IF @NormalizedQuestion=N'' RETURN;
    DECLARE @Key binary(32)=HASHBYTES('SHA2_256',CONVERT(varbinary(max),@NormalizedQuestion));
    BEGIN TRANSACTION;
    IF EXISTS(SELECT 1 FROM MES.FVN_AiUnansweredQuestion WITH(UPDLOCK,HOLDLOCK) WHERE QuestionKey=@Key)
    BEGIN
        UPDATE MES.FVN_AiUnansweredQuestion
        SET OccurrenceCount=OccurrenceCount+1,
            LastSeenAtUtc=SYSUTCDATETIME(),
            SiteCode=COALESCE(@SiteCode,SiteCode),
            AskedBy=COALESCE(@AskedBy,AskedBy),
            SourceCode=@SourceCode,
            LastError=@LastError
        WHERE QuestionKey=@Key;
    END
    ELSE
    BEGIN
        INSERT MES.FVN_AiUnansweredQuestion
            (QuestionKey,NormalizedQuestion,SampleQuestion,SiteCode,AskedBy,SourceCode,LastError)
        VALUES
            (@Key,@NormalizedQuestion,COALESCE(NULLIF(@SampleQuestion,N''),@NormalizedQuestion),
             @SiteCode,@AskedBy,@SourceCode,@LastError);
    END;
    COMMIT TRANSACTION;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_AI_UnansweredQuestion_List',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_List AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_List
    @Status varchar(16)='OPEN',
    @Top int=100
AS
BEGIN
    SET NOCOUNT ON;
    IF @Top<1 OR @Top>500 SET @Top=100;
    SELECT TOP(@Top) NormalizedQuestion,SampleQuestion,SiteCode,AskedBy,SourceCode,
        OccurrenceCount,FirstSeenAtUtc,LastSeenAtUtc,LastError,Status
    FROM MES.FVN_AiUnansweredQuestion
    WHERE Status=@Status
    ORDER BY OccurrenceCount DESC,LastSeenAtUtc DESC;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='341')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('341',N'Centralized AI unanswered-question backlog');
GO
