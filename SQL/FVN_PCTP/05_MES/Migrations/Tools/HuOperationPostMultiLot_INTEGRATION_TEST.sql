/*
  Diagnostics/HuOperationPostMultiLot_INTEGRATION_TEST.sql   (SQL Server 2016+, chạy trong FVN_PCTP)

  Kiểm thử tích hợp MES.usp_FVN_HandlingUnitOperation_Post với HU NHIỀU LOT (điều kiện để chuyển reader này REVIEW -> MULTILOT_READY, xem 316/373).
  CHỈ CHẠY TRÊN DB DEV / BẢN RESTORE. Script gọi proc thật nhưng mỗi kịch bản nằm trong transaction riêng và luôn ROLLBACK;
  chỉ SEQUENCE/IDENTITY bị tiêu thụ. Kết quả cuối cùng ở bảng #Res (các result set trung gian của proc được gọi có thể bỏ qua).

  Kịch bản:
    S1  SPLIT HU nguồn 2 LOT, có đủ dòng mọi LOT   -> POST thành công; Q từng LOT bảo toàn; nguồn RETIRED; đầu ra IN_STOCK; gọi lại không đổi gì
    S2  SPLIT HU nguồn 2 LOT nhưng thiếu dòng LOT B -> bị chặn lỗi 65301 (373), HU nguồn không bị RETIRED
    S4  MERGE hai HU khác LOT thành 1 HU nhiều LOT   -> POST thành công, bảo toàn; SKIP nếu thiếu quy cách đóng gói (63963/63964)
    S5  Hai chứng từ cùng một HU nguồn               -> chứng từ thứ hai không được POST; nguồn chỉ RETIRED một lần
  S6 (hai người cùng ghi sổ một chứng từ) cần hai cửa sổ SSMS, hướng dẫn ở cuối file.

  Điều kiện: Phase 1 ACTIVE, MULTILOT_HU_MODE=ALLOW_FG hoặc ALLOW, có >= 2 LOT loại FG cùng PartNo cùng Site.
  Chưa được chạy trên SQL Server thật khi viết; nếu lỗi ở bước dựng dữ liệu (fixture), thông báo lỗi nêu rõ bước.
*/
SET NOCOUNT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON; SET XACT_ABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66000,N'Chỉ chạy trong FVN_PCTP (DB dev).',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus='ACTIVE') THROW 66001,N'Phase 1 chưa ACTIVE.',1;
IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE'),'BLOCK')='BLOCK' THROW 66002,N'MULTILOT_HU_MODE đang BLOCK; không thể tạo HU nhiều LOT để test.',1;
IF @@TRANCOUNT<>0 THROW 66003,N'Đang có transaction mở; đóng lại trước khi chạy.',1;

IF OBJECT_ID(N'tempdb..#Cfg') IS NOT NULL DROP TABLE #Cfg;
IF OBJECT_ID(N'tempdb..#Res') IS NOT NULL DROP TABLE #Res;
CREATE TABLE #Cfg(Site nvarchar(30),Actor nvarchar(128),PartNo nvarchar(100),LotA bigint,LotB bigint);
CREATE TABLE #Res(Seq int IDENTITY,Scenario nvarchar(60),Verdict varchar(8),Detail nvarchar(1000));

DECLARE @Site nvarchar(30),@Part nvarchar(100);
SELECT TOP(1) @Site=ml.SiteCode,@Part=ml.PartNo
FROM MES.FVN_MaterialLot ml WHERE ml.LotType='FG'
GROUP BY ml.SiteCode,ml.PartNo HAVING COUNT(*)>=2 ORDER BY COUNT(*) DESC,ml.SiteCode,ml.PartNo;
IF @Site IS NULL THROW 66004,N'Không có 2 LOT FG cùng PartNo + Site để test.',1;
INSERT #Cfg(Site,Actor,PartNo,LotA,LotB)
SELECT @Site,N'TEST-373',@Part,MIN(x.MaterialLotId),MAX(x.MaterialLotId)
FROM (SELECT TOP(2) MaterialLotId FROM MES.FVN_MaterialLot WHERE SiteCode=@Site AND PartNo=@Part AND LotType='FG' ORDER BY MaterialLotId) x;
SELECT * FROM #Cfg;
GO
/* Dựng một HU: 1 hoặc 2 LOT, SEALED; tùy chọn đưa vào IN_STOCK (nguồn) và/hoặc in tem PRINTED (đầu ra). */
IF OBJECT_ID(N'tempdb..#MakeHu') IS NOT NULL DROP PROCEDURE #MakeHu;
GO
CREATE PROCEDURE #MakeHu
    @Site nvarchar(30),@Actor nvarchar(128),@LotId bigint,@Qty decimal(19,6),
    @LotId2 bigint=NULL,@Qty2 decimal(19,6)=NULL,@InStock bit=0,@Print bit=0,@Hu bigint OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Qr nvarchar(120),@Key nvarchar(180),@Pid bigint;
    EXEC MES.usp_FVN_HandlingUnit_Create @SiteCode=@Site,@HandlingUnitType='BOX',@CreatedBy=@Actor,@HandlingUnitId=@Hu OUTPUT,@QrPayload=@Qr OUTPUT;
    EXEC MES.usp_FVN_HandlingUnit_AddLot @HandlingUnitId=@Hu,@MaterialLotId=@LotId,@PackedQty=@Qty,@Actor=@Actor;
    IF @LotId2 IS NOT NULL
        EXEC MES.usp_FVN_HandlingUnit_AddLot @HandlingUnitId=@Hu,@MaterialLotId=@LotId2,@PackedQty=@Qty2,@Actor=@Actor;
    EXEC MES.usp_FVN_HandlingUnit_Seal @HandlingUnitId=@Hu,@Actor=@Actor;
    IF @InStock=1
    BEGIN
        SET @Key=N'T373-STOCK-'+CONVERT(nvarchar(20),@Hu)+N'-'+CONVERT(nvarchar(36),NEWID());
        EXEC MES.usp_FVN_HandlingUnit_Transition @HandlingUnitId=@Hu,@ToState='IN_STOCK',@EventType='RECEIVED_INTO_STOCK',
             @IdempotencyKey=@Key,@ActorCode=@Actor,@ReturnResult=0;
    END;
    IF @Print=1
    BEGIN
        SET @Key=N'T373-PRINT-'+CONVERT(nvarchar(20),@Hu)+N'-'+CONVERT(nvarchar(36),NEWID());
        EXEC MES.usp_FVN_HandlingUnit_LabelPrintRequest @QrPayload=@Qr,@PrintPurpose='ORIGINAL',
             @LabelTemplateCode=N'T373',@LabelTemplateVersion=N'1',@RequestedBy=@Actor,@IdempotencyKey=@Key;
        SELECT TOP(1) @Pid=LabelPrintId FROM MES.FVN_HandlingUnitLabelPrint WHERE HandlingUnitId=@Hu ORDER BY LabelPrintId DESC;
        EXEC MES.usp_FVN_HandlingUnit_LabelPrintComplete @LabelPrintId=@Pid,@PrintStatus='PRINTED',@PrinterName=N'T373';
    END;
END;
GO
/* ======================= S1: SPLIT đủ LOT + bảo toàn + idempotent ======================= */
DECLARE @Site nvarchar(30),@Actor nvarchar(128),@Part nvarchar(100),@LotA bigint,@LotB bigint;
SELECT @Site=Site,@Actor=Actor,@Part=PartNo,@LotA=LotA,@LotB=LotB FROM #Cfg;
DECLARE @S bigint,@O1 bigint,@O2 bigint,@Op bigint,@Key nvarchar(180),@Step nvarchar(80)=N'fixture',
        @a0 decimal(19,6),@b0 decimal(19,6),@a1 decimal(19,6),@b1 decimal(19,6),@ev0 int,@ev1 int,
        @sS varchar(24),@s1 varchar(24),@s2 varchar(24),@ok bit=0,@detail nvarchar(1000)=N'';
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=30,@LotId2=@LotB,@Qty2=20,@InStock=1,@Hu=@S OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=30,@Print=1,@Hu=@O1 OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotB,@Qty=20,@Print=1,@Hu=@O2 OUTPUT;
    SET @Step=N'snapshot-trước';
    SELECT @a0=ISNULL(SUM(c.PackedQty),0) FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=c.HandlingUnitId
     WHERE c.MaterialLotId=@LotA AND l.LifecycleState IN('IN_STOCK','RESERVED','HOLD');
    SELECT @b0=ISNULL(SUM(c.PackedQty),0) FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=c.HandlingUnitId
     WHERE c.MaterialLotId=@LotB AND l.LifecycleState IN('IN_STOCK','RESERVED','HOLD');
    SET @Step=N'tạo chứng từ'; SET @Key=N'T373-S1-'+CONVERT(nvarchar(36),NEWID());
    EXEC MES.usp_FVN_HandlingUnitOperation_Create @SiteCode=@Site,@OperationType='SPLIT',@Reason=N'T373 S1',@IdempotencyKey=@Key,@ActorCode=@Actor,@OperationId=@Op OUTPUT;
    SET @Step=N'thêm dòng';
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=1,@LineRole='SOURCE',@HandlingUnitId=@S, @MaterialLotId=@LotA,@PartNo=@Part,@Quantity=30,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=2,@LineRole='SOURCE',@HandlingUnitId=@S, @MaterialLotId=@LotB,@PartNo=@Part,@Quantity=20,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=3,@LineRole='OUTPUT',@HandlingUnitId=@O1,@MaterialLotId=@LotA,@PartNo=@Part,@Quantity=30,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=4,@LineRole='OUTPUT',@HandlingUnitId=@O2,@MaterialLotId=@LotB,@PartNo=@Part,@Quantity=20,@ActorCode=@Actor;
    SET @Step=N'Post lần 1';
    EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=@Op,@ActorCode=@Actor;
    SET @Step=N'kiểm tra';
    SELECT @a1=ISNULL(SUM(c.PackedQty),0) FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=c.HandlingUnitId
     WHERE c.MaterialLotId=@LotA AND l.LifecycleState IN('IN_STOCK','RESERVED','HOLD');
    SELECT @b1=ISNULL(SUM(c.PackedQty),0) FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=c.HandlingUnitId
     WHERE c.MaterialLotId=@LotB AND l.LifecycleState IN('IN_STOCK','RESERVED','HOLD');
    SELECT @sS=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@S;
    SELECT @s1=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@O1;
    SELECT @s2=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@O2;
    SELECT @ev0=COUNT(*) FROM MES.FVN_HandlingUnitLifecycleEvent WHERE OperationId=@Op;
    SET @Step=N'Post lần 2 (gọi lại)';
    EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=@Op,@ActorCode=@Actor;
    SELECT @ev1=COUNT(*) FROM MES.FVN_HandlingUnitLifecycleEvent WHERE OperationId=@Op;
    SET @ok=CASE WHEN @a1=@a0 AND @b1=@b0 AND @sS='RETIRED' AND @s1='IN_STOCK' AND @s2='IN_STOCK' AND @ev0=@ev1 AND @ev0=3 THEN 1 ELSE 0 END;
    SET @detail=CONCAT(N'Q LOT A ',@a0,N'->',@a1,N'; LOT B ',@b0,N'->',@b1,N'; nguồn=',@sS,N'; đầu ra=',@s1,N'/',@s2,N'; sự kiện vòng đời ',@ev0,N'->',@ev1,N' (mong đợi 3->3)');
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    SET @ok=0; SET @detail=CONCAT(N'Lỗi ở bước "',@Step,N'": ',ERROR_NUMBER(),N' ',ERROR_MESSAGE());
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
END CATCH;
INSERT #Res(Scenario,Verdict,Detail) VALUES(N'S1 SPLIT đủ LOT',CASE WHEN @ok=1 THEN 'PASS' ELSE 'FAIL' END,@detail);
GO
/* ======================= S2: SPLIT thiếu dòng LOT B -> phải bị chặn 65301 ======================= */
DECLARE @Site nvarchar(30),@Actor nvarchar(128),@Part nvarchar(100),@LotA bigint,@LotB bigint;
SELECT @Site=Site,@Actor=Actor,@Part=PartNo,@LotA=LotA,@LotB=LotB FROM #Cfg;
DECLARE @S bigint,@O1 bigint,@O2 bigint,@Op bigint,@Key nvarchar(180),@Step nvarchar(80)=N'fixture',
        @err int=NULL,@sS varchar(24),@verdict varchar(8),@detail nvarchar(1000)=N'';
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=30,@LotId2=@LotB,@Qty2=20,@InStock=1,@Hu=@S OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=10,@Print=1,@Hu=@O1 OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=20,@Print=1,@Hu=@O2 OUTPUT;
    SET @Step=N'tạo chứng từ'; SET @Key=N'T373-S2-'+CONVERT(nvarchar(36),NEWID());
    EXEC MES.usp_FVN_HandlingUnitOperation_Create @SiteCode=@Site,@OperationType='SPLIT',@Reason=N'T373 S2',@IdempotencyKey=@Key,@ActorCode=@Actor,@OperationId=@Op OUTPUT;
    SET @Step=N'thêm dòng (cố ý thiếu LOT B của nguồn)';
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=1,@LineRole='SOURCE',@HandlingUnitId=@S, @MaterialLotId=@LotA,@PartNo=@Part,@Quantity=30,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=2,@LineRole='OUTPUT',@HandlingUnitId=@O1,@MaterialLotId=@LotA,@PartNo=@Part,@Quantity=10,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=3,@LineRole='OUTPUT',@HandlingUnitId=@O2,@MaterialLotId=@LotA,@PartNo=@Part,@Quantity=20,@ActorCode=@Actor;
    SET @Step=N'Post';
    EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=@Op,@ActorCode=@Actor;
    SET @verdict='FAIL'; SET @detail=N'Post THÀNH CÔNG dù thiếu dòng LOT B: HU nguồn bị RETIRED và 20 của LOT B mất khỏi sổ HU.';
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    SET @err=ERROR_NUMBER();
    SELECT @sS=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@S;
    SET @verdict=CASE WHEN @err=65301 AND @sS='IN_STOCK' THEN 'PASS' ELSE 'FAIL' END;
    SET @detail=CONCAT(N'Lỗi ',@err,N' ở bước "',@Step,N'": ',ERROR_MESSAGE(),N' | nguồn sau lỗi=',@sS,N' (mong đợi 65301 và IN_STOCK)');
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
END CATCH;
INSERT #Res(Scenario,Verdict,Detail) VALUES(N'S2 SPLIT thiếu LOT',@verdict,@detail);
GO
/* ======================= S4: MERGE hai HU khác LOT -> 1 HU nhiều LOT ======================= */
DECLARE @Site nvarchar(30),@Actor nvarchar(128),@Part nvarchar(100),@LotA bigint,@LotB bigint;
SELECT @Site=Site,@Actor=Actor,@Part=PartNo,@LotA=LotA,@LotB=LotB FROM #Cfg;
DECLARE @S1 bigint,@S2 bigint,@O bigint,@Op bigint,@Key nvarchar(180),@Step nvarchar(80)=N'fixture',
        @a0 decimal(19,6),@b0 decimal(19,6),@a1 decimal(19,6),@b1 decimal(19,6),@st1 varchar(24),@st2 varchar(24),@stO varchar(24),
        @verdict varchar(8),@detail nvarchar(1000)=N'',@err int;
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=30,@InStock=1,@Hu=@S1 OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotB,@Qty=20,@InStock=1,@Hu=@S2 OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=30,@LotId2=@LotB,@Qty2=20,@Print=1,@Hu=@O OUTPUT;
    SELECT @a0=ISNULL(SUM(c.PackedQty),0) FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=c.HandlingUnitId
     WHERE c.MaterialLotId=@LotA AND l.LifecycleState IN('IN_STOCK','RESERVED','HOLD');
    SELECT @b0=ISNULL(SUM(c.PackedQty),0) FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=c.HandlingUnitId
     WHERE c.MaterialLotId=@LotB AND l.LifecycleState IN('IN_STOCK','RESERVED','HOLD');
    SET @Step=N'tạo chứng từ'; SET @Key=N'T373-S4-'+CONVERT(nvarchar(36),NEWID());
    EXEC MES.usp_FVN_HandlingUnitOperation_Create @SiteCode=@Site,@OperationType='MERGE',@Reason=N'T373 S4',@IdempotencyKey=@Key,@ActorCode=@Actor,@OperationId=@Op OUTPUT;
    SET @Step=N'thêm dòng';
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=1,@LineRole='SOURCE',@HandlingUnitId=@S1,@MaterialLotId=@LotA,@PartNo=@Part,@Quantity=30,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=2,@LineRole='SOURCE',@HandlingUnitId=@S2,@MaterialLotId=@LotB,@PartNo=@Part,@Quantity=20,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=3,@LineRole='OUTPUT',@HandlingUnitId=@O, @MaterialLotId=@LotA,@PartNo=@Part,@Quantity=30,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op,@LineNo=4,@LineRole='OUTPUT',@HandlingUnitId=@O, @MaterialLotId=@LotB,@PartNo=@Part,@Quantity=20,@ActorCode=@Actor;
    SET @Step=N'Post';
    EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=@Op,@ActorCode=@Actor;
    SELECT @a1=ISNULL(SUM(c.PackedQty),0) FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=c.HandlingUnitId
     WHERE c.MaterialLotId=@LotA AND l.LifecycleState IN('IN_STOCK','RESERVED','HOLD');
    SELECT @b1=ISNULL(SUM(c.PackedQty),0) FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=c.HandlingUnitId
     WHERE c.MaterialLotId=@LotB AND l.LifecycleState IN('IN_STOCK','RESERVED','HOLD');
    SELECT @st1=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@S1;
    SELECT @st2=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@S2;
    SELECT @stO=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@O;
    SET @verdict=CASE WHEN @a1=@a0 AND @b1=@b0 AND @st1='RETIRED' AND @st2='RETIRED' AND @stO='IN_STOCK' THEN 'PASS' ELSE 'FAIL' END;
    SET @detail=CONCAT(N'Q LOT A ',@a0,N'->',@a1,N'; LOT B ',@b0,N'->',@b1,N'; nguồn=',@st1,N'/',@st2,N'; đầu ra=',@stO);
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    SET @err=ERROR_NUMBER();
    SET @verdict=CASE WHEN @err IN(63963,63964) THEN 'SKIP' ELSE 'FAIL' END;
    SET @detail=CONCAT(N'Lỗi ',@err,N' ở bước "',@Step,N'": ',ERROR_MESSAGE(),CASE WHEN @err IN(63963,63964) THEN N' | cần khai báo quy cách đóng gói của mã hàng để test MERGE' ELSE N'' END);
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
END CATCH;
INSERT #Res(Scenario,Verdict,Detail) VALUES(N'S4 MERGE khác LOT',@verdict,@detail);
GO
/* ======================= S5: hai chứng từ cùng một HU nguồn ======================= */
DECLARE @Site nvarchar(30),@Actor nvarchar(128),@Part nvarchar(100),@LotA bigint,@LotB bigint;
SELECT @Site=Site,@Actor=Actor,@Part=PartNo,@LotA=LotA,@LotB=LotB FROM #Cfg;
DECLARE @S bigint,@O1 bigint,@O2 bigint,@O3 bigint,@O4 bigint,@Op1 bigint,@Op2 bigint,@Key nvarchar(180),@Step nvarchar(80)=N'fixture',
        @err int=NULL,@retired int,@verdict varchar(8),@detail nvarchar(1000)=N'';
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=30,@LotId2=@LotB,@Qty2=20,@InStock=1,@Hu=@S OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=30,@Print=1,@Hu=@O1 OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotB,@Qty=20,@Print=1,@Hu=@O2 OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotA,@Qty=30,@Print=1,@Hu=@O3 OUTPUT;
    EXEC #MakeHu @Site=@Site,@Actor=@Actor,@LotId=@LotB,@Qty=20,@Print=1,@Hu=@O4 OUTPUT;
    SET @Step=N'tạo chứng từ 1'; SET @Key=N'T373-S5a-'+CONVERT(nvarchar(36),NEWID());
    EXEC MES.usp_FVN_HandlingUnitOperation_Create @SiteCode=@Site,@OperationType='SPLIT',@Reason=N'T373 S5a',@IdempotencyKey=@Key,@ActorCode=@Actor,@OperationId=@Op1 OUTPUT;
    SET @Step=N'thêm dòng chứng từ 1';
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op1,@LineNo=1,@LineRole='SOURCE',@HandlingUnitId=@S, @MaterialLotId=@LotA,@PartNo=@Part,@Quantity=30,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op1,@LineNo=2,@LineRole='SOURCE',@HandlingUnitId=@S, @MaterialLotId=@LotB,@PartNo=@Part,@Quantity=20,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op1,@LineNo=3,@LineRole='OUTPUT',@HandlingUnitId=@O1,@MaterialLotId=@LotA,@PartNo=@Part,@Quantity=30,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op1,@LineNo=4,@LineRole='OUTPUT',@HandlingUnitId=@O2,@MaterialLotId=@LotB,@PartNo=@Part,@Quantity=20,@ActorCode=@Actor;
    SET @Step=N'tạo chứng từ 2'; SET @Key=N'T373-S5b-'+CONVERT(nvarchar(36),NEWID());
    EXEC MES.usp_FVN_HandlingUnitOperation_Create @SiteCode=@Site,@OperationType='SPLIT',@Reason=N'T373 S5b',@IdempotencyKey=@Key,@ActorCode=@Actor,@OperationId=@Op2 OUTPUT;
    SET @Step=N'thêm dòng chứng từ 2 (cùng nguồn)';
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op2,@LineNo=1,@LineRole='SOURCE',@HandlingUnitId=@S, @MaterialLotId=@LotA,@PartNo=@Part,@Quantity=30,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op2,@LineNo=2,@LineRole='SOURCE',@HandlingUnitId=@S, @MaterialLotId=@LotB,@PartNo=@Part,@Quantity=20,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op2,@LineNo=3,@LineRole='OUTPUT',@HandlingUnitId=@O3,@MaterialLotId=@LotA,@PartNo=@Part,@Quantity=30,@ActorCode=@Actor;
    EXEC MES.usp_FVN_HandlingUnitOperation_AddLine @OperationId=@Op2,@LineNo=4,@LineRole='OUTPUT',@HandlingUnitId=@O4,@MaterialLotId=@LotB,@PartNo=@Part,@Quantity=20,@ActorCode=@Actor;
    SET @Step=N'Post chứng từ 1';
    EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=@Op1,@ActorCode=@Actor;
    SET @Step=N'Post chứng từ 2 (phải lỗi)';
    EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=@Op2,@ActorCode=@Actor;
    SET @verdict='FAIL'; SET @detail=N'Cả hai chứng từ cùng nguồn đều POST được: HU nguồn bị dùng hai lần (nhân đôi số lượng ở các HU đầu ra).';
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    SET @err=ERROR_NUMBER();
    SELECT @retired=COUNT(*) FROM MES.FVN_HandlingUnitLifecycleEvent WHERE HandlingUnitId=@S AND ToState='RETIRED';
    SET @verdict=CASE WHEN @Step LIKE N'Post chứng từ 2%' AND @retired=1 THEN 'PASS'
                      WHEN @Step LIKE N'thêm dòng chứng từ 2%' THEN 'PASS' ELSE 'FAIL' END;
    SET @detail=CONCAT(N'Lỗi ',@err,N' ở bước "',@Step,N'": ',ERROR_MESSAGE(),N' | số lần nguồn RETIRED=',@retired,
                       CASE WHEN @Step LIKE N'thêm dòng chứng từ 2%' THEN N' (chặn ngay khi thêm dòng, chấp nhận được)' ELSE N' (mong đợi lỗi ở Post 2 và RETIRED=1)' END);
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
END CATCH;
INSERT #Res(Scenario,Verdict,Detail) VALUES(N'S5 hai chứng từ cùng nguồn',@verdict,@detail);
GO
SELECT Seq,Scenario,Verdict,Detail FROM #Res ORDER BY Seq;
SELECT CASE WHEN EXISTS(SELECT 1 FROM #Res WHERE Verdict='FAIL') THEN N'CÓ KỊCH BẢN FAIL: giữ Post ở REVIEW'
            WHEN (SELECT COUNT(*) FROM #Res WHERE Verdict='PASS')>=3 THEN N'ĐẠT (kèm S6 thủ công): có thể ghi Evidence và chuyển Post sang MULTILOT_READY'
            ELSE N'CHƯA ĐỦ: còn kịch bản SKIP' END AS KetLuan;
GO
IF OBJECT_ID(N'tempdb..#MakeHu') IS NOT NULL DROP PROCEDURE #MakeHu;
GO
/* ======================= S6 (thủ công, hai cửa sổ SSMS): hai người cùng POST một chứng từ =======================
   Cần một chứng từ DRAFT đã dựng xong và COMMIT sẵn (làm như S1 nhưng thay ROLLBACK bằng COMMIT, ghi lại @Op), trên DB dev.
   Cửa sổ A:  BEGIN TRAN; EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=<Op>,@ActorCode=N'A'; WAITFOR DELAY '00:00:15'; COMMIT;
   Cửa sổ B (chạy ngay sau A): EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=<Op>,@ActorCode=N'B';
   Mong đợi: B chờ A (khóa UPDLOCK,HOLDLOCK), sau khi A COMMIT thì B trả về chứng từ đã POSTED mà KHÔNG sinh thêm sự kiện:
     SELECT COUNT(*) FROM MES.FVN_HandlingUnitLifecycleEvent WHERE OperationId=<Op>;   -- bằng số HU của chứng từ (không gấp đôi)
     SELECT PostedBy FROM MES.FVN_HandlingUnitOperation WHERE OperationId=<Op>;        -- = N'A'
   Sau test, dọn dữ liệu test (HU/chứng từ TEST-373) trên DB dev. */
