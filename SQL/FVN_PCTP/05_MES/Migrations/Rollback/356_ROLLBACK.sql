/* Rollback 356: trả usp_FVN_ComponentHU_LabelData về bản trước 356 (đã backup trong MES.FVN_Proc356Backup). Không mất dữ liệu. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65630,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='356') THROW 65631,N'356 chưa được áp dụng.',1;
DECLARE @def nvarchar(max)=(SELECT DefinitionBefore FROM MES.FVN_Proc356Backup WHERE ModuleName=N'MES.usp_FVN_ComponentHU_LabelData');
IF @def IS NULL THROW 65632,N'Không có backup định nghĩa trước 356.',1;
SET @def=STUFF(@def,CHARINDEX(N'CREATE',@def),6,N'ALTER');
EXEC(@def);
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='356';
PRINT N'356 đã gỡ.';
GO
