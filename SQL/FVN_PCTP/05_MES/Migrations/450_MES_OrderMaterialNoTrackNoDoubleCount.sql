/*
 Migration 450: CreateFromPlan (190) không tính đôi mã đã được ApplyNoTrackPolicy (198) thêm NO_TRACK_LEAF.
 198 giữ dòng khai triển cũ và thêm dòng mới; 190 cộng cả hai. Chỉ sửa thủ tục, KHÔNG sửa dữ liệu / lệnh cũ.
 THROW 64520-64529. CHƯA CHẠY trên SQL Server: áp trên bản sao trước.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64520, N'Chỉ chạy trong FVN_PCTP.', 1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN ('190','198')) <> 2
    THROW 64521, N'Cần migration 190 và 198.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '450') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_CreateFromPlan', N'P'));
    DECLARE @a nvarchar(400) = N'WHERE x.ComponentDemandId=@DemandId AND x.Disposition IN(''BUY_LEAF'',''MAKE_TRACKED'',''NO_TRACK_LEAF'')';
    IF @def IS NULL OR CHARINDEX(@a, @def) = 0 OR CHARINDEX(@a, @def, CHARINDEX(@a, @def) + 1) > 0
        THROW 64522, N'CreateFromPlan khác bản 190; vá tay.', 1;
    SET @def = REPLACE(@def, @a, @a + N'
      /* 450: dòng do 198 thêm (bằng cả dòng demand) trùng với khai triển gốc thì không cộng lần hai. */
      AND NOT (x.Disposition=''NO_TRACK_LEAF'' AND x.RequiredQty=dl.RequiredQty
               AND EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandExpansion o
                          WHERE o.ComponentDemandId=x.ComponentDemandId AND o.ComponentPartNo=x.ComponentPartNo
                            AND o.Disposition IN(''BUY_LEAF'',''MAKE_TRACKED'')))');
    DECLARE @p int = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64523, N'Không đọc được định nghĩa thủ tục.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('450', N'Order material: do not double count NO_TRACK leaf added by 198');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
