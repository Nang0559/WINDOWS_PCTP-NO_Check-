/* Rollback 259. Roll back the application first. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61800,N'Rollback 259 chỉ chạy trong FVN_PCTP.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @d nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete',N'P'));
    IF @d IS NULL THROW 61802,N'Không đọc được MES.usp_FVN_ProductionOperation_Complete.',1;
    IF CHARINDEX(N'/*G259Out*/',@d)>0
    BEGIN
        DECLARE @Old1 nvarchar(600)=N'IF @OutputSlotId IS NULL /*G259Out*/ SET @OutputSlotId=MES.ufn_FVN_DefaultWipSlot(@Site,@Part,CASE WHEN @NextStepId IS NULL THEN 1 ELSE 0 END);
    IF @OutputSlotId IS NULL THROW 53441';
        DECLARE @New1 nvarchar(600)=N'IF @OutputSlotId IS NULL THROW 53441';
        DECLARE @Old2 nvarchar(600)=N'IF @InputSlotId IS NULL /*G259In*/ SELECT @InputSlotId=OutputSlotId FROM MES.FVN_ProductionOperationExecution WHERE OperationExecutionId=@PrevExecutionId;
     IF @InputSlotId IS NULL THROW 53438';
        DECLARE @New2 nvarchar(600)=N'IF @InputSlotId IS NULL THROW 53438';
        IF (DATALENGTH(@d)-DATALENGTH(REPLACE(@d,@Old1,N'')))/DATALENGTH(@Old1)<>1
            THROW 61803,N'Không tìm thấy đúng 1 đoạn Slot đầu vào. Dừng để tránh sửa nhầm.',1;
        SET @d=REPLACE(@d,@Old1,@New1);
        IF (DATALENGTH(@d)-DATALENGTH(REPLACE(@d,@Old2,N'')))/DATALENGTH(@Old2)<>1
            THROW 61804,N'Không tìm thấy đúng 1 đoạn Slot đầu ra. Dừng để tránh sửa nhầm.',1;
        SET @d=REPLACE(@d,@Old2,@New2);
        DECLARE @At int=CHARINDEX(N'CREATE',@d);
        IF @At=0 THROW 61805,N'Không tìm thấy CREATE trong định nghĩa.',1;
        SET @d=STUFF(@d,@At,6,N'ALTER');
        EXEC sys.sp_executesql @d;
    END;
    IF OBJECT_ID(N'MES.ufn_FVN_DefaultWipSlot',N'FN') IS NOT NULL DROP FUNCTION MES.ufn_FVN_DefaultWipSlot;
    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='259';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
