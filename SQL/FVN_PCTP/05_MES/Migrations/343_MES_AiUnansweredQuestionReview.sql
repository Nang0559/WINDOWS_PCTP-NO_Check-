/*
 Migration 343: approved answers for the centralized unanswered-question queue.
 SQL Server 2016 / compatibility level 130.
 Only an administrator-approved answer becomes reusable knowledge.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64300,N'Migration 343 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='341')
 THROW 64301,N'Cần áp dụng migration 341 trước.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_AI_UnansweredQuestion_FindApproved',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_FindApproved AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_FindApproved
    @NormalizedQuestion nvarchar(1000)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Key binary(32)=HASHBYTES('SHA2_256',CONVERT(varbinary(max),LTRIM(RTRIM(ISNULL(@NormalizedQuestion,N'')))));
    SELECT TOP(1) ApprovedAnswer
    FROM MES.FVN_AiUnansweredQuestion
    WHERE QuestionKey=@Key AND Status='APPROVED'
      AND NULLIF(LTRIM(RTRIM(ApprovedAnswer)),N'') IS NOT NULL;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_AI_UnansweredQuestion_Approve',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_Approve AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_Approve
    @NormalizedQuestion nvarchar(1000),
    @ApprovedAnswer nvarchar(max),
    @ReviewedBy nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @NormalizedQuestion=LTRIM(RTRIM(ISNULL(@NormalizedQuestion,N'')));
    SET @ApprovedAnswer=LTRIM(RTRIM(ISNULL(@ApprovedAnswer,N'')));
    IF @NormalizedQuestion=N'' OR @ApprovedAnswer=N'' OR NULLIF(LTRIM(RTRIM(@ReviewedBy)),N'') IS NULL
        THROW 64302,N'Câu hỏi, câu trả lời và người duyệt là bắt buộc.',1;
    IF LEN(@ApprovedAnswer)>12000 THROW 64303,N'Câu trả lời duyệt tối đa 12.000 ký tự.',1;
    DECLARE @Key binary(32)=HASHBYTES('SHA2_256',CONVERT(varbinary(max),@NormalizedQuestion));
    UPDATE MES.FVN_AiUnansweredQuestion
    SET Status='APPROVED',ApprovedAnswer=@ApprovedAnswer,
        ReviewedBy=@ReviewedBy,ReviewedAtUtc=SYSUTCDATETIME(),LastError=NULL
    WHERE QuestionKey=@Key;
    IF @@ROWCOUNT=0 THROW 64304,N'Không tìm thấy câu hỏi trong hàng đợi.',1;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_AI_UnansweredQuestion_Defer',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_Defer AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_UnansweredQuestion_Defer
    @NormalizedQuestion nvarchar(1000),
    @ReviewedBy nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Key binary(32)=HASHBYTES('SHA2_256',CONVERT(varbinary(max),LTRIM(RTRIM(ISNULL(@NormalizedQuestion,N'')))));
    UPDATE MES.FVN_AiUnansweredQuestion
    SET Status='DEFERRED',ReviewedBy=@ReviewedBy,ReviewedAtUtc=SYSUTCDATETIME()
    WHERE QuestionKey=@Key AND Status='OPEN';
    IF @@ROWCOUNT=0 THROW 64305,N'Không tìm thấy câu hỏi OPEN để hoãn.',1;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='343')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('343',N'AI unanswered question review and approved answers');
GO
