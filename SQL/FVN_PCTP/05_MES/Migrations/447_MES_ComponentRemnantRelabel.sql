/* 447: Tem lẻ linh kiện - DÁN LẠI TEM TẠI CHỖ cho thùng dùng dở ở 30-WIP.
   Giữ nguyên HandlingUnitId/PackedQty/sự kiện/sổ kho (không SPLIT_OUT/IN). Chỉ đổi LabelId + QrPayload, lưu vết QR cũ và chặn QR cũ.
   Chạy bằng sqlcmd -b. Rollback: Rollback/447_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 69800,N'Migration 447 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='447') THROW 69801,N'Migration 447 đã chạy.',1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_ResolveQr',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_LabelPrint_Request',N'P') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrintContent',N'U') IS NULL
 OR OBJECT_ID(N'MES.ufn_FVN_QrV3SingleLotMatches',N'FN') IS NULL
 THROW 69802,N'Thiếu đối tượng tiền đề (186/296/383/384/407).',1;
BEGIN TRANSACTION;

CREATE TABLE MES.FVN_HandlingUnitRelabel(
 RelabelId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_HandlingUnitRelabel PRIMARY KEY,
 HandlingUnitId bigint NOT NULL CONSTRAINT FK_FVN_HURelabel_HU REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
 SiteCode nvarchar(30) NOT NULL,
 /* Cùng collation với FVN_HandlingUnit.LabelId (374), nếu không sẽ lỗi 468. */
 OldLabelId varchar(36) COLLATE Latin1_General_100_BIN2 NULL, NewLabelId varchar(36) COLLATE Latin1_General_100_BIN2 NOT NULL,
 OldQrPayload nvarchar(850) NOT NULL, OldQrHash binary(32) NOT NULL, NewQrPayload nvarchar(850) NOT NULL,
 PackedQty decimal(19,6) NOT NULL, RemainingQty decimal(19,6) NOT NULL,
 ProductionLotId bigint NULL, ActorCode nvarchar(128) NOT NULL,
 CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HURelabel_At DEFAULT SYSUTCDATETIME(),
 CONSTRAINT UQ_FVN_HURelabel_NewLabel UNIQUE(NewLabelId));
CREATE INDEX IX_FVN_HURelabel_OldQr ON MES.FVN_HandlingUnitRelabel(OldQrHash);
CREATE INDEX IX_FVN_HURelabel_HU ON MES.FVN_HandlingUnitRelabel(HandlingUnitId,RelabelId);

/* QR đã tách không được gắn lại cho bất kỳ HU nào. */
EXEC(N'CREATE TRIGGER MES.tr_FVN_HandlingUnit_RetiredQr ON MES.FVN_HandlingUnit AFTER INSERT,UPDATE AS
BEGIN
 SET NOCOUNT ON;
 IF NOT UPDATE(QrPayload) RETURN;
 IF EXISTS(SELECT 1 FROM inserted i JOIN MES.FVN_HandlingUnitRelabel r
   ON r.OldQrHash=CONVERT(binary(32),HASHBYTES(''SHA2_256'',CONVERT(varbinary(1700),i.QrPayload)))
  AND r.OldQrPayload COLLATE Latin1_General_100_BIN2=i.QrPayload COLLATE Latin1_General_100_BIN2)
  THROW 69803,N''QR này đã tách và vô hiệu; không được gắn lại cho HU.'',1;
END;');

EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Relabel_Plan @HandlingUnitId bigint AS
BEGIN
 SET NOCOUNT ON;
 SELECT h.HandlingUnitId,h.SiteCode,h.QrPayload AS CurrentQr,h.LabelId AS CurrentLabelId,c.PartNo,ml.LotNo,
  COALESCE(NULLIF(c.Uom,N''''),NULLIF(ip.UnitMeas,N''''),N''PCS'') AS Uom,
  b.WipRemainingQty AS RemainingQty,c.PackedQty,
  CONVERT(bit,CASE WHEN h.HandlingUnitStatus=''SEALED'' AND b.ConsumedQty>0 AND b.WipRemainingQty>0
    AND b.WipRemainingQty<c.PackedQty AND b.PartNotIssuedQty=0
    AND (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent x WHERE x.HandlingUnitId=h.HandlingUnitId)=1
   THEN 1 ELSE 0 END) AS Needed,
  CONVERT(bit,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitRelabel r WHERE r.HandlingUnitId=h.HandlingUnitId
    AND r.NewLabelId=h.LabelId AND r.RemainingQty=b.WipRemainingQty) THEN 1 ELSE 0 END) AS AlreadyDone
 FROM MES.FVN_HandlingUnit h
 JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
 JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId AND b.MaterialLotId=c.MaterialLotId
 JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
 LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=h.SiteCode AND ip.PartNo=c.PartNo
 WHERE h.HandlingUnitId=@HandlingUnitId;
END;');

/* Danh sách thùng dùng dở của LOT sản xuất: in mới, in tiếp, in lại mà không cần quét. */
EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Relabel_List @ProductionLotId bigint AS
BEGIN
 SET NOCOUNT ON;
 SELECT h.HandlingUnitId,h.ContainerCode,c.PartNo,ml.LotNo,c.PackedQty,b.WipRemainingQty AS RemainingQty,
  CASE WHEN r.RelabelId IS NULL THEN N''CHƯA CÓ TEM LẺ'' ELSE ISNULL(p.PrintStatus,N''CHƯA IN'') END AS LabelState
 FROM MES.FVN_HandlingUnit h
 JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
 JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId AND b.MaterialLotId=c.MaterialLotId
 JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
 LEFT JOIN MES.FVN_HandlingUnitRelabel r ON r.HandlingUnitId=h.HandlingUnitId AND r.NewLabelId=h.LabelId AND r.RemainingQty=b.WipRemainingQty
 OUTER APPLY(SELECT TOP(1) x.PrintStatus FROM MES.FVN_HandlingUnitLabelPrint x
   WHERE x.LabelSubjectType=''HU'' AND x.LabelSubjectId=h.HandlingUnitId AND x.QrPayloadSnapshot=h.QrPayload
   ORDER BY x.LabelPrintId DESC) p
 WHERE h.HandlingUnitStatus=''SEALED'' AND b.WipRemainingQty>0 AND b.WipRemainingQty<c.PackedQty AND b.PartNotIssuedQty=0
  AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=h.HandlingUnitId
     AND e.EventType=''CONSUME_FROM_WIP'' AND e.ProductionLotId=@ProductionLotId)
 ORDER BY c.PartNo,h.ContainerCode;
END;');

EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Relabel_Apply
 @HandlingUnitId bigint,@ExpectedOldQr nvarchar(850),@NewLabelId varchar(36),@NewQr nvarchar(850),@ExpectedQty decimal(19,6),
 @Uom nvarchar(20),@ProductionLotId bigint=NULL,@LabelTemplateCode nvarchar(80),@LabelTemplateVersion nvarchar(40),@ActorCode nvarchar(128)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @Res nvarchar(255)=CONCAT(N''FVN_TemHandlingUnit:'',@HandlingUnitId),@Lock int,
   @Site nvarchar(30),@OldQr nvarchar(850),@OldLabel varchar(36),@Status varchar(16),@Life varchar(24),
   @LotId bigint,@Part nvarchar(100),@LotNo nvarchar(120),@Packed decimal(19,6),@Remain decimal(19,6),
   @Consumed decimal(19,6),@PartNotIssued decimal(19,6),@Purpose varchar(8),@Reason varchar(20),@Disp varchar(16),
   @Note nvarchar(300),@Key nvarchar(180),@PrintId bigint;
  EXEC @Lock=sys.sp_getapplock @Resource=@Res,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
  IF @Lock<0 THROW 69810,N''Không khóa được thùng để dán lại tem.'',1;
  SELECT @Site=SiteCode,@OldQr=QrPayload,@OldLabel=LabelId,@Status=HandlingUnitStatus
  FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@HandlingUnitId;
  IF @Site IS NULL THROW 69811,N''Không tìm thấy thùng.'',1;
  /* Gửi lặp cùng LabelId/QR: coi như đã xong. */
  IF @OldLabel=@NewLabelId AND @OldQr=@NewQr
     AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitRelabel WHERE NewLabelId=@NewLabelId AND HandlingUnitId=@HandlingUnitId)
  BEGIN COMMIT; SELECT @HandlingUnitId AS HandlingUnitId,@Site AS SiteCode,@NewQr AS NewQr; RETURN; END;
  IF @OldQr<>@ExpectedOldQr THROW 69812,N''Tem thùng đã thay đổi ở máy khác; tải lại rồi thử lại.'',1;
  IF @Status<>''SEALED'' THROW 69813,N''Chỉ dán lại tem cho thùng SEALED.'',1;
  SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HandlingUnitId;
  IF @Life IN(''VOID'',''RETIRED'',''CONSUMED'',''SHIPPED'',''HOLD'') THROW 69814,N''Trạng thái thùng không cho phép dán lại tem.'',1;
  IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HandlingUnitId)<>1
   THROW 69815,N''Thùng nhiều LOT chưa hỗ trợ tem lẻ.'',1;
  SELECT @LotId=c.MaterialLotId,@Part=c.PartNo,@LotNo=ml.LotNo,@Packed=c.PackedQty
  FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
  WHERE c.HandlingUnitId=@HandlingUnitId;
  SELECT @Remain=WipRemainingQty,@Consumed=ConsumedQty,@PartNotIssued=PartNotIssuedQty
  FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId=@HandlingUnitId AND MaterialLotId=@LotId;
  IF ISNULL(@Consumed,0)<=0 OR ISNULL(@Remain,0)<=0 OR @Remain>=@Packed OR @PartNotIssued<>0
   THROW 69816,N''Thùng không ở trạng thái dùng dở tại WIP.'',1;
  IF @Remain<>@ExpectedQty THROW 69817,N''Số lượng còn lại đã thay đổi; tải lại rồi thử lại.'',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WHERE LabelSubjectType=''HU'' AND LabelSubjectId=@HandlingUnitId AND PrintStatus=''REQUESTED'')
   THROW 69818,N''Thùng còn yêu cầu in chưa kết thúc; in/hủy yêu cầu đó trước khi dán lại tem.'',1;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity WHERE LabelId=@NewLabelId AND SiteCode=@Site AND LabelCategory=''COMPONENT'' AND LabelType=''CARTON'')
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE LabelId=@NewLabelId)
   THROW 69819,N''LabelId mới không hợp lệ.'',1;
  IF MES.ufn_FVN_QrV3SingleLotMatches(@NewQr,@NewLabelId,''COMPONENT'',''CARTON'',@Site,@Part,@LotNo,@Remain,@Uom)=0
   THROW 69820,N''QR mới không khớp Site/PartNo/LOT/số lượng còn lại/đơn vị.'',1;

  INSERT MES.FVN_HandlingUnitRelabel(HandlingUnitId,SiteCode,OldLabelId,NewLabelId,OldQrPayload,OldQrHash,NewQrPayload,
    PackedQty,RemainingQty,ProductionLotId,ActorCode)
  VALUES(@HandlingUnitId,@Site,@OldLabel,@NewLabelId,@OldQr,CONVERT(binary(32),HASHBYTES(''SHA2_256'',CONVERT(varbinary(1700),@OldQr))),
    @NewQr,@Packed,@Remain,@ProductionLotId,@ActorCode);
  UPDATE MES.FVN_HandlingUnit SET QrPayload=@NewQr,LabelId=@NewLabelId WHERE HandlingUnitId=@HandlingUnitId;
  UPDATE MES.FVN_ComponentLot SET QrPayload=@NewQr,LabelId=@NewLabelId WHERE HandlingUnitId=@HandlingUnitId AND QrPayload=@OldQr;

  /* Cùng quy tắc ORIGINAL/REPRINT của usp_FVN_LabelPrint_Request. */
  SET @Purpose=''ORIGINAL'';
  IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WHERE LabelSubjectType=''HU'' AND LabelSubjectId=@HandlingUnitId AND PrintStatus IN(''PRINTED'',''FAILED''))
     OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLot c JOIN MES.FVN_ComponentLotLabelHistory x ON x.ComponentLotId=c.ComponentLotId
               WHERE c.QrPayload=@NewQr AND x.ActionCode=''INITIAL_PRINT'')
   SELECT @Purpose=''REPRINT'',@Reason=''OTHER'',@Disp=''REMOVED'',
          @Note=CONCAT(N''Tem lẻ: còn '',CONVERT(nvarchar(40),@Remain),N''/'',CONVERT(nvarchar(40),@Packed));
  SET @Key=CONCAT(N''RELABEL-PRINT:'',@NewLabelId);
  EXEC MES.usp_FVN_LabelPrint_Request @LabelSubjectType=''HU'',@LabelSubjectId=@HandlingUnitId,@QrPayload=@NewQr,
   @PrintPurpose=@Purpose,@ReprintReason=@Reason,@ReprintNote=@Note,@PreviousLabelDisposition=@Disp,@ReplacesLabelPrintId=NULL,
   @LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,@CopyCount=1,@RequestedBy=@ActorCode,@IdempotencyKey=@Key;
  SELECT @PrintId=LabelPrintId FROM MES.FVN_HandlingUnitLabelPrint WHERE IdempotencyKey=@Key;
  IF @PrintId IS NULL THROW 69821,N''Không tạo được yêu cầu in tem lẻ.'',1;
  /* Snapshot nội dung = số còn lại (nếu để trigger 407 tự chụp sẽ lấy PackedQty cũ). In lại sẽ sao chép từ dòng này. */
  INSERT MES.FVN_HandlingUnitLabelPrintContent(LabelPrintId,HandlingUnitId,MaterialLotId,QrPayload,PartNo,LotNo,Quantity,Uom)
  VALUES(@PrintId,@HandlingUnitId,@LotId,@NewQr,@Part,@LotNo,@Remain,@Uom);
  COMMIT;
  SELECT @HandlingUnitId AS HandlingUnitId,@Site AS SiteCode,@NewQr AS NewQr;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK;
  THROW;
 END CATCH
END;');

/* Vá hai cổng nhận QR: báo rõ tem đã tách (ResolveQr có nhánh dự phòng theo lịch sử in nên bắt buộc chặn). */
CREATE TABLE MES.FVN_ModuleBackup_447(ObjectName sysname NOT NULL PRIMARY KEY,OriginalDefinition nvarchar(max) NOT NULL);
DECLARE @T TABLE(Seq int IDENTITY,Name sysname,Anchor nvarchar(200),Guard nvarchar(1000));
INSERT @T(Name,Anchor,Guard) VALUES
(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit',N'IF @HuId IS NULL THROW 58621',
 N'IF @HuId IS NULL AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitRelabel WHERE OldQrHash=CONVERT(binary(32),HASHBYTES(''SHA2_256'',CONVERT(varbinary(1700),@HandlingUnitQrPayload)))) THROW 69830,N''Tem cũ đã tách, không còn hiệu lực. Hãy quét TEM LẺ mới dán trên thùng.'',1; /*447*/
     '),
(N'MES.usp_FVN_HandlingUnit_ResolveQr',N'DECLARE @r TABLE(',
 N'IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitRelabel WHERE OldQrHash=CONVERT(binary(32),HASHBYTES(''SHA2_256'',CONVERT(varbinary(1700),@QrPayload)))) THROW 69831,N''Tem cũ đã tách, không còn hiệu lực. Hãy quét TEM LẺ mới dán trên thùng.'',1; /*447*/
    ');
DECLARE @i int=1,@n sysname,@a nvarchar(200),@g nvarchar(1000),@d nvarchar(max),@p int,@msg nvarchar(400);
WHILE @i<=2
BEGIN
 SELECT @n=Name,@a=Anchor,@g=Guard FROM @T WHERE Seq=@i;
 SET @d=OBJECT_DEFINITION(OBJECT_ID(@n));
 IF (DATALENGTH(@d)-DATALENGTH(REPLACE(@d,@a,N'')))/DATALENGTH(@a)<>1
 BEGIN SET @msg=CONCAT(N'447: không tìm đúng một điểm neo trong ',@n); THROW 69832,@msg,1; END;
 INSERT MES.FVN_ModuleBackup_447 VALUES(@n,@d);
 SET @d=STUFF(@d,CHARINDEX(@a,@d),0,@g);
 SET @p=CHARINDEX(N'CREATE',@d);
 SET @d=STUFF(@d,@p,6,N'ALTER');
 EXEC sys.sp_executesql @d;
 SET @i+=1;
END;

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('447',N'Component remnant relabel in place');
COMMIT;
GO
