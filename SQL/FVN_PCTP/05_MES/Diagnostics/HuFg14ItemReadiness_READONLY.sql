/*
  Diagnostics/HuFg14ItemReadiness_READONLY.sql  (CHỈ ĐỌC, SQL Server 2016, chạy trong FVN_PCTP)

  Chấm trên DB thật 14 hạng mục của docs/HU_FG_14_ITEM_READINESS.md: mỗi hạng mục có phần kiểm tra được bằng truy vấn thì đếm ra ở đây;
  phần chỉ kiểm tra được bằng thao tác (màn hình, in tem, hai người cùng thao tác) có dòng MANUAL trỏ tới ca kiểm thử trong tài liệu.
  Đây là mức "đã xác nhận trên DB" của hạng mục chỉ khi Status = OK; mọi giá trị khác là việc còn lại.
  Status:  OK (0)  ·  BLOCKER (cổng chặn, >0)  ·  ATTENTION (cần xem, >0)  ·  INFO (số tham khảo)  ·  MANUAL  ·  ERROR (không đọc được, xem Note).
  Không INSERT/UPDATE/DELETE/EXEC thủ tục ghi; chỉ sp_executesql các câu SELECT dựng sẵn bên dưới.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60940,N'Chỉ chạy trong FVN_PCTP.',1;

DECLARE @C TABLE(Seq int IDENTITY(1,1) PRIMARY KEY, Item int NOT NULL, Code nvarchar(50) NOT NULL, Kind varchar(8) NOT NULL, Descr nvarchar(300) NOT NULL, Stmt nvarchar(max) NULL);
DECLARE @flag nvarchar(300)=N'ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE''),''BLOCK'')';

/* 1 - Kích hoạt Giai đoạn 1 (đếm lại các điều kiện chính của migration 300; đầy đủ: HandlingUnitPhase1ActivationReadiness.sql) */
INSERT @C(Item,Code,Kind,Descr,Stmt) VALUES
 (1,N'I01_PHASE1_NOT_ACTIVE',  'INFO', N'Giai đoạn 1 chưa ACTIVE (1 = chưa)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus<>''ACTIVE'';'),
 (1,N'I01_HU_NO_LIFECYCLE',    'GATE', N'HU chưa có lifecycle (60081)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnit h WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId);'),
 (1,N'I01_LEGACY_UNCLASSIFIED','GATE', N'HU còn LEGACY_UNCLASSIFIED (60082)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState=''LEGACY_UNCLASSIFIED'';'),
 (1,N'I01_OPERATION_DRAFT',    'GATE', N'Chứng từ HU còn DRAFT (60084)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitOperation WHERE OperationStatus=''DRAFT'';'),
 (1,N'I01_LABEL_REQUESTED',    'GATE', N'Yêu cầu in tem còn REQUESTED (60085)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus=''REQUESTED'';'),
 (1,N'I01_OLD_DOCS_OPEN',      'GATE', N'Phiếu tách/ghép kiểu cũ còn OPEN (60086)', N'SELECT @c=(SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitSplitMerge WHERE Status=''OPEN'')+(SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status=''OPEN'')+(SELECT COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status=''OPEN'');'),
 (1,N'I01_TERMINAL_STILL_SEALED','GATE',N'HU RETIRED/CONSUMED/SHIPPED/VOID/HOLD nhưng vật lý vẫn SEALED (60087)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId WHERE l.LifecycleState IN(''RETIRED'',''CONSUMED'',''SHIPPED'',''VOID'',''HOLD'') AND h.HandlingUnitStatus=''SEALED'';');
/* 2, 3 - Reader nhiều LOT và cổng ALLOW_FG (migration 313 / 316) */
INSERT @C(Item,Code,Kind,Descr,Stmt) VALUES
 (2,N'I02_FG_READER_NOT_READY','GATE', N'Reader phạm vi FG còn GUARDED/REVIEW (chặn ALLOW_FG, 61321)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope=''FG'' AND Status IN(''GUARDED'',''REVIEW'');'),
 (2,N'I02_NONFG_READER_NOT_READY','INFO',N'Reader NON_FG còn GUARDED/REVIEW (chỉ chặn ALLOW đầy đủ, không chặn ALLOW_FG)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope<>''FG'' AND Status IN(''GUARDED'',''REVIEW'');'),
 (3,N'I03_ALLOW_FG_WOULD_BE_REFUSED','GATE',N'Số lý do SetMultiLotMode(ALLOW_FG) sẽ bị từ chối: Phase 1 chưa ACTIVE (+1) và số reader FG chưa sẵn sàng', N'SELECT @c=(SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus<>''ACTIVE'')+(SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope=''FG'' AND Status IN(''GUARDED'',''REVIEW''));');
/* 4 - Hàng có thùng HU: tồn khả dụng đối chiếu với nội dung HU đang IN_STOCK/RESERVED (tham khảo: hàng NO_TRACK / không theo HU là hợp lệ) */
INSERT @C(Item,Code,Kind,Descr,Stmt) VALUES
 (4,N'I04_LOT_STOCK_NOT_COVERED_BY_HU','INFO',N'(Site,Part,LOT) có tồn AVAILABLE lớn hơn tổng nội dung HU IN_STOCK/RESERVED', N'SELECT @c=COUNT_BIG(*) FROM (SELECT b.SiteCode,b.PartNo,b.MaterialLotId FROM MES.FVN_InventoryBalance b LEFT JOIN (SELECT hu.SiteCode,c.PartNo,c.MaterialLotId,SUM(c.PackedQty) AS Qty FROM MES.FVN_HandlingUnit hu JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=hu.HandlingUnitId JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=hu.HandlingUnitId WHERE l.LifecycleState IN(''IN_STOCK'',''RESERVED'') GROUP BY hu.SiteCode,c.PartNo,c.MaterialLotId) h ON h.SiteCode=b.SiteCode AND h.PartNo=b.PartNo AND h.MaterialLotId=b.MaterialLotId WHERE b.StockState=''AVAILABLE'' AND b.MaterialLotId IS NOT NULL GROUP BY b.SiteCode,b.PartNo,b.MaterialLotId,h.Qty HAVING SUM(b.OnHandQty)>ISNULL(h.Qty,0)+0.000001) x;'),
 (4,N'I04_HU_CONTENT_EXCEEDS_STOCK','ATTENTION',N'(Site,Part,LOT) có tổng nội dung HU IN_STOCK/RESERVED lớn hơn tồn AVAILABLE+RESERVED (lifecycle lệch tồn kho)', N'SELECT @c=COUNT_BIG(*) FROM (SELECT hu.SiteCode,c.PartNo,c.MaterialLotId,SUM(c.PackedQty) AS Qty FROM MES.FVN_HandlingUnit hu JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=hu.HandlingUnitId JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=hu.HandlingUnitId WHERE l.LifecycleState IN(''IN_STOCK'',''RESERVED'') GROUP BY hu.SiteCode,c.PartNo,c.MaterialLotId) h WHERE h.Qty>ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b WHERE b.SiteCode=h.SiteCode AND b.PartNo=h.PartNo AND b.MaterialLotId=h.MaterialLotId AND b.StockState IN(''AVAILABLE'',''RESERVED'')),0)+0.000001;');
/* 5 - Một LOT / HU khi chưa mở nhiều LOT */
INSERT @C(Item,Code,Kind,Descr,Stmt) VALUES
 (5,N'I05_MULTILOT_HU_WHILE_BLOCK','ATTENTION',N'HU nhiều LOT trong khi MULTILOT_HU_MODE=BLOCK (phải = 0)', N'SELECT @c=CASE WHEN '+@flag+N'=''BLOCK'' THEN (SELECT COUNT_BIG(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) d) ELSE 0 END;'),
 (5,N'I05_MULTILOT_HU_TOTAL','INFO',N'Tổng HU nhiều LOT hiện có', N'SELECT @c=COUNT_BIG(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) d;');
/* 9 - FIFO: số mã bật EnforceFifo (cổng 240/317 chỉ áp cho các mã này) */
INSERT @C(Item,Code,Kind,Descr,Stmt) VALUES
 (9,N'I09_ENFORCE_FIFO_PARTS','INFO',N'Số cấu hình FIFO đang EnforceFifo=1 (cổng giao hàng 240/317 chỉ chặn các mã này)', N'SELECT @c=COUNT_BIG(*) FROM dbo.FVN_ItemFifoConfig WHERE EnforceFifo=1;');
/* 11, 12 - In tem trước ghi sổ; ghi sổ và RETIRED nguồn */
INSERT @C(Item,Code,Kind,Descr,Stmt) VALUES
 (11,N'I11_LABEL_REQUESTED_OVER_1D','ATTENTION',N'Yêu cầu in tem REQUESTED quá 1 ngày (in dở)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus=''REQUESTED'' AND RequestedAtUtc<DATEADD(DAY,-1,SYSUTCDATETIME());'),
 (11,N'I11_ACTIVE_HU_LABEL_NOT_PRINTED','GATE',N'HU FVN-HU đang hoạt động có yêu cầu in mới nhất chưa PRINTED (60075)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId OUTER APPLY(SELECT TOP(1) p.PrintStatus FROM MES.FVN_HandlingUnitLabelPrint p WHERE p.LabelSubjectType=''HU'' AND p.LabelSubjectId=h.HandlingUnitId ORDER BY p.LabelPrintId DESC) latest WHERE h.QrPayload LIKE N''FVN-HU:%'' AND l.LifecycleState IN(''CREATED'',''AWAITING_RECEIPT'',''IN_STOCK'',''RESERVED'',''HOLD'') AND ISNULL(latest.PrintStatus,'''')<>''PRINTED'';'),
 (12,N'I12_POSTED_SOURCE_NOT_RETIRED','ATTENTION',N'Chứng từ SPLIT/MERGE đã POSTED mà HU nguồn chưa RETIRED', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitOperation o JOIN MES.FVN_HandlingUnitOperationLine ol ON ol.OperationId=o.OperationId AND ol.LineRole=''SOURCE'' JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=ol.HandlingUnitId WHERE o.OperationStatus=''POSTED'' AND o.OperationType IN(''SPLIT'',''MERGE'') AND l.LifecycleState<>''RETIRED'';'),
 (12,N'I12_POSTED_NOT_BALANCED_PER_LOT','ATTENTION',N'Chứng từ SPLIT/MERGE đã POSTED nhưng tổng nguồn ≠ tổng đầu ra ở một LOT', N'SELECT @c=COUNT_BIG(*) FROM (SELECT ol.OperationId,ol.MaterialLotId FROM MES.FVN_HandlingUnitOperationLine ol JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=ol.OperationId WHERE o.OperationStatus=''POSTED'' AND o.OperationType IN(''SPLIT'',''MERGE'') GROUP BY ol.OperationId,ol.MaterialLotId HAVING SUM(CASE WHEN ol.LineRole=''SOURCE'' THEN ol.Quantity ELSE 0 END)<>SUM(CASE WHEN ol.LineRole=''OUTPUT'' THEN ol.Quantity ELSE 0 END)) q;'),
 (12,N'I12_POSTED_OUTPUT_STILL_CREATED','ATTENTION',N'HU đầu ra của chứng từ POSTED còn lifecycle CREATED', N'SELECT @c=COUNT_BIG(DISTINCT ol.HandlingUnitId) FROM MES.FVN_HandlingUnitOperation o JOIN MES.FVN_HandlingUnitOperationLine ol ON ol.OperationId=o.OperationId AND ol.LineRole=''OUTPUT'' JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=ol.HandlingUnitId WHERE o.OperationStatus=''POSTED'' AND l.LifecycleState=''CREATED'';');
/* 13, 14 - Phiếu kiểu cũ */
INSERT @C(Item,Code,Kind,Descr,Stmt) VALUES
 (13,N'I13_FG_LOT_COMBINE_OPEN','GATE',N'FgLotCombine (phiếu 304/305) còn OPEN', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status=''OPEN'';'),
 (14,N'I14_SPLITMERGE_OPEN','GATE',N'FVN_HandlingUnitSplitMerge còn OPEN (60086)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitSplitMerge WHERE Status=''OPEN'';'),
 (14,N'I14_COMPONENT_COMBINE_OPEN','GATE',N'ComponentLotCombine còn OPEN (60086)', N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status=''OPEN'';');
/* Các hạng mục chỉ kiểm tra bằng thao tác */
INSERT @C(Item,Code,Kind,Descr,Stmt) VALUES
 (6, N'M06_SPLIT_BY_LOT',   'MANUAL',N'Tách thùng nhiều LOT: ca T1-T4 trong docs/HU_FG_14_ITEM_READINESS.md',NULL),
 (7, N'M07_SCAN_QR',        'MANUAL',N'Quét QR hai HU nguyên khác LOT: ca G1-G2',NULL),
 (8, N'M08_PACK_QTY',       'MANUAL',N'Chọn số lượng ghép theo quy cách / nhỏ hơn quy cách: ca G3-G4',NULL),
 (10,N'M10_FLAG_BUTTON',    'MANUAL',N'Cờ BLOCK khóa nút GHÉP & IN TEM nhưng vẫn xem trước; quyền theo vai trò: ca G5',NULL);

DECLARE @R TABLE(Seq int PRIMARY KEY, Item int, Code nvarchar(50), Kind varchar(8), Descr nvarchar(300), Cnt bigint NULL, Status varchar(10) NOT NULL, Note nvarchar(500) NULL);
DECLARE @i int=1,@n int=(SELECT COUNT(*) FROM @C),@item int,@code nvarchar(50),@kind varchar(8),@descr nvarchar(300),@stmt nvarchar(max),@cnt bigint;
WHILE @i<=@n
BEGIN
    SELECT @item=Item,@code=Code,@kind=Kind,@descr=Descr,@stmt=Stmt FROM @C WHERE Seq=@i;
    SET @cnt=NULL;
    IF @kind='MANUAL'
        INSERT @R(Seq,Item,Code,Kind,Descr,Cnt,Status) VALUES(@i,@item,@code,@kind,@descr,NULL,'MANUAL');
    ELSE
    BEGIN TRY
        EXEC sys.sp_executesql @stmt,N'@c bigint OUTPUT',@c=@cnt OUTPUT;
        INSERT @R(Seq,Item,Code,Kind,Descr,Cnt,Status)
        VALUES(@i,@item,@code,@kind,@descr,@cnt,
               CASE WHEN @kind='INFO' THEN 'INFO'
                    WHEN ISNULL(@cnt,1)=0 THEN 'OK'
                    WHEN @kind='GATE' THEN 'BLOCKER' ELSE 'ATTENTION' END);
    END TRY
    BEGIN CATCH
        INSERT @R(Seq,Item,Code,Kind,Descr,Cnt,Status,Note) VALUES(@i,@item,@code,@kind,@descr,NULL,'ERROR',LEFT(ERROR_MESSAGE(),500));
    END CATCH;
    SET @i=@i+1;
END;

/* Kết quả 1: từng kiểm tra */
SELECT Item,Code,Status,Cnt AS [Count],Descr,Note FROM @R ORDER BY Item,Seq;
/* Kết quả 2: tóm tắt theo hạng mục (OK chỉ khi mọi kiểm tra DB của hạng mục đều OK/INFO) */
SELECT Item,
       SUM(CASE WHEN Status='BLOCKER' THEN 1 ELSE 0 END) AS Blockers,
       SUM(CASE WHEN Status='ATTENTION' THEN 1 ELSE 0 END) AS Attention,
       SUM(CASE WHEN Status='ERROR' THEN 1 ELSE 0 END) AS Unreadable,
       SUM(CASE WHEN Status='MANUAL' THEN 1 ELSE 0 END) AS ManualChecks,
       CASE WHEN SUM(CASE WHEN Status IN('BLOCKER','ATTENTION','ERROR') THEN 1 ELSE 0 END)>0 THEN 'NOT_READY'
            WHEN SUM(CASE WHEN Status='MANUAL' THEN 1 ELSE 0 END)>0 THEN 'NEEDS_MANUAL_TEST'
            ELSE 'DB_CHECKS_OK' END AS DbResult
FROM @R GROUP BY Item ORDER BY Item;
/* Kết quả 3: cờ và reader còn chặn ALLOW_FG */
SELECT FlagCode,FlagValue,UpdatedBy,UpdatedAtUtc FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode IN('MULTILOT_HU_MODE','LEGACY_HU_TRANSFORM_MODE');
SELECT N'PHASE1' AS Item,PhaseStatus,CutoverAtUtc,CutoverBy FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;
SELECT N'BLOCKS_ALLOW_FG' AS Item,ReaderName,ReaderGroup,Status,Evidence FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope='FG' AND Status IN('GUARDED','REVIEW') ORDER BY ReaderGroup,ReaderName;
