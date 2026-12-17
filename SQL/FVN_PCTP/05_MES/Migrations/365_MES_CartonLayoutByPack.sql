/*
 Migration 365: chia thùng giao theo quy cách.
  1. Ghép cùng LOT được phép khi mọi thùng nguồn là thùng lẻ; MỌI thùng ghép không vượt quy cách.
  2. Một kế hoạch LOT ra nhiều thùng kết quả; một dòng giao có nhiều thùng ghép.
  3. Trigger giữ tem cho phép chứng từ SPLIT / MERGE của chính kế hoạch.
 Vá tại chỗ, không khớp thì dừng và không sửa gì. Cần 363. Chạy TRƯỚC khi cài bản ứng dụng mới.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64100,N'Migration 365 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='365') RETURN;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='363') THROW 64101,N'Chạy migration 363 trước.',1;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max), @a int, @b int, @h int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post'));
IF @d IS NULL THROW 64102,N'Thiếu usp_FVN_HandlingUnitOperation_Post.',1;
IF CHARINDEX(N'IF (SELECT COUNT(DISTINCT MaterialLotId) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''SOURCE'')<2',@d)=0 THROW 64103,N'Không khớp đoạn cần vá trong usp_FVN_HandlingUnitOperation_Post.',1;
IF CHARINDEX(N'DECLARE @Pack362',@d)=0 THROW 64103,N'Không khớp đoạn cần vá trong usp_FVN_HandlingUnitOperation_Post.',1;
IF CHARINDEX(N'HAVING COUNT(DISTINCT MaterialLotId)>1 AND SUM(Quantity)>@Pack362',@d)=0 THROW 64103,N'Không khớp đoạn cần vá trong usp_FVN_HandlingUnitOperation_Post.',1;
IF CHARINDEX(N'THROW 63963',@d)=0 THROW 64103,N'Không khớp đoạn cần vá trong usp_FVN_HandlingUnitOperation_Post.',1;
SET @a=CHARINDEX(N'IF (SELECT COUNT(DISTINCT MaterialLotId) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''SOURCE'')<2',@d); SET @b=CHARINDEX(N'DECLARE @Pack362',@d);
IF @b<=@a THROW 64104,N'Thứ tự điều kiện MERGE không như mong đợi.',1;
SET @d=STUFF(@d,@a,@b-@a,N'');
SET @d=REPLACE(@d,N'HAVING COUNT(DISTINCT MaterialLotId)>1 AND SUM(Quantity)>@Pack362',N'HAVING SUM(Quantity)>@Pack362');
SET @a=CHARINDEX(N'THROW 63963',@d); SET @b=CHARINDEX(N',1;',@d,@a)+3;
SET @d=STUFF(@d,@b,0,N'
    IF (SELECT COUNT(DISTINCT MaterialLotId) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''SOURCE'')<2
       AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''SOURCE''
                  GROUP BY HandlingUnitId HAVING SUM(Quantity)>=@Pack362)
        THROW 63965,N''Cùng LOT chỉ được gộp các thùng lẻ.'',1;');
SET @h=PATINDEX(N'%CREATE%PROC%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.trg_FVN_HUOperationLine_LotPlanHold'));
IF @d IS NULL THROW 64102,N'Thiếu trg_FVN_HUOperationLine_LotPlanHold.',1;
IF CHARINDEX(N'o.IdempotencyKey<>N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-MERGE''',@d)=0 THROW 64103,N'Không khớp đoạn cần vá trong trg_FVN_HUOperationLine_LotPlanHold.',1;
SET @d=REPLACE(@d,N'o.IdempotencyKey<>N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-MERGE''',N'o.IdempotencyKey NOT LIKE N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-%''');
SET @h=PATINDEX(N'%CREATE%TRIGGER%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.trg_FVN_HUMaterialEvent_LotPlanHold'));
IF @d IS NULL THROW 64102,N'Thiếu trg_FVN_HUMaterialEvent_LotPlanHold.',1;
IF CHARINDEX(N'o.IdempotencyKey=N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-MERGE''',@d)=0 THROW 64103,N'Không khớp đoạn cần vá trong trg_FVN_HUMaterialEvent_LotPlanHold.',1;
SET @d=REPLACE(@d,N'o.IdempotencyKey=N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-MERGE''',N'o.IdempotencyKey LIKE N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-%''');
SET @h=PATINDEX(N'%CREATE%TRIGGER%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
IF OBJECT_ID(N'MES.FVN_LotPlanResult',N'U') IS NULL
    CREATE TABLE MES.FVN_LotPlanResult
    (LotPlanId bigint NOT NULL REFERENCES MES.FVN_LotPlan(LotPlanId), BoxNo int NOT NULL, ResultQr nvarchar(120) NOT NULL,
     CONSTRAINT PK_FVN_LotPlanResult PRIMARY KEY(LotPlanId,BoxNo));
EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotPlan_AddResult @LotPlanId bigint,@BoxNo int,@ResultQr nvarchar(120) AS
BEGIN
    SET NOCOUNT ON;
    UPDATE MES.FVN_LotPlanResult SET ResultQr=LTRIM(RTRIM(@ResultQr)) WHERE LotPlanId=@LotPlanId AND BoxNo=@BoxNo;
    IF @@ROWCOUNT=0 INSERT MES.FVN_LotPlanResult(LotPlanId,BoxNo,ResultQr) VALUES(@LotPlanId,@BoxNo,LTRIM(RTRIM(@ResultQr)));
END');
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    EXEC(N'GRANT EXECUTE ON OBJECT::MES.usp_FVN_LotPlan_AddResult TO MES_Operator;');
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_LotPlanFreeHu'));
IF @d IS NULL THROW 64102,N'Thiếu vw_FVN_LotPlanFreeHu.',1;
IF CHARINDEX(N'AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlan p WHERE p.PlanStatus=''LINKED'' AND p.ResultQr=b.QrPayload)',@d)=0 THROW 64103,N'Không khớp đoạn cần vá trong vw_FVN_LotPlanFreeHu.',1;
SET @d=REPLACE(@d,N'AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlan p WHERE p.PlanStatus=''LINKED'' AND p.ResultQr=b.QrPayload)',N'AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlan p WHERE p.PlanStatus=''LINKED'' AND p.ResultQr=b.QrPayload)
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlanResult r JOIN MES.FVN_LotPlan p ON p.LotPlanId=r.LotPlanId
                 WHERE p.PlanStatus=''LINKED'' AND r.ResultQr=b.QrPayload)');
SET @h=PATINDEX(N'%CREATE%VIEW%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_LotPlanHeldHu'));
IF @d IS NULL THROW 64102,N'Thiếu vw_FVN_LotPlanHeldHu.',1;
IF CHARINDEX(N'SELECT h.HandlingUnitId,p.LotPlanId,''RESULT''',@d)=0 THROW 64103,N'Không khớp đoạn cần vá trong vw_FVN_LotPlanHeldHu.',1;
SET @d=REPLACE(@d,N'SELECT h.HandlingUnitId,p.LotPlanId,''RESULT''',N'SELECT h.HandlingUnitId,p.LotPlanId,''RESULT''
FROM MES.FVN_LotPlanResult r JOIN MES.FVN_LotPlan p ON p.LotPlanId=r.LotPlanId
JOIN MES.FVN_HandlingUnit h ON h.QrPayload=r.ResultQr AND h.SiteCode=p.SiteCode
WHERE p.PlanStatus=''LINKED''
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=h.HandlingUnitId
                 AND e.EventType IN(''ISSUE_TO_WIP'',''DIRECT_ISSUE'',''REPLACEMENT_ISSUE''))
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim k WHERE k.HandlingUnitId=h.HandlingUnitId AND k.ClaimStatus<>''RELEASED'')
UNION ALL
SELECT h.HandlingUnitId,p.LotPlanId,''RESULT''');
SET @h=PATINDEX(N'%CREATE%VIEW%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
IF EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_DeliveryLineHuMerge_ActiveLine' AND object_id=OBJECT_ID(N'MES.FVN_DeliveryLineHuMerge'))
BEGIN
    DROP INDEX UX_FVN_DeliveryLineHuMerge_ActiveLine ON MES.FVN_DeliveryLineHuMerge;
    CREATE INDEX IX_FVN_DeliveryLineHuMerge_Line ON MES.FVN_DeliveryLineHuMerge(DeliverySessionLineId,Status);
END;
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('365',N'Carton layout by pack quantity');
COMMIT;
GO
