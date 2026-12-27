/*
  Read-only precheck v2 cho migration 303 (receipt-HU forward repair).
  KHÔNG DDL / DML. SQL Server 2016 compatible. Chạy trong FVN_PCTP.

  Khác bản v1: kiểm tra TẤT CẢ điều kiện THROW của 303 (60301-60308), kể cả việc usp_FVN_ComponentReceipt_Post đã có
  @LabelTemplateCode/@LabelTemplateVersion và truyền @ReceiptLineId=@ReceiptLineId vào helper (60306), điều mà v1 không kiểm.
  Mỗi kiểm tra chạy trong TRY/CATCH: thiếu đối tượng chỉ hiện ERROR, không làm script dừng.

  Kind=GATE : Status OK / BLOCKER / ERROR. BLOCKER hoặc ERROR nghĩa là 303 sẽ dừng (THROW) hoặc không an toàn để chạy.
  Kind=INFO : Status PRESENT / MISSING. MISSING là bình thường TRƯỚC 303 (303 sẽ tạo); chỉ cần PRESENT sau khi chạy.
  Dòng VERDICT ở cuối: CAN_RUN_303 = YES khi mọi GATE đều OK.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60350,N'Precheck chỉ chạy trong FVN_PCTP.',1;

DECLARE @C TABLE(Seq int IDENTITY(1,1) PRIMARY KEY, Code nvarchar(60) NOT NULL, Kind varchar(6) NOT NULL, Descr nvarchar(300) NOT NULL, Stmt nvarchar(max) NOT NULL);
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'G60301_LEDGER_300_PRESENT','GATE',N'Ledger 300 phải có (60301)',N'SELECT @c=CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion=''300'') THEN 0 ELSE 1 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'G60302_LEDGER_303_ABSENT','GATE',N'Ledger 303 chưa được ghi (60302)',N'SELECT @c=CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion=''303'') THEN 1 ELSE 0 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'G60303_PHASE1_PREPARING','GATE',N'FVN_HandlingUnitPhase1Control có đúng 1 dòng ControlId=1 và PhaseStatus=PREPARING (60303)',N'SELECT @c=CASE WHEN OBJECT_ID(N''MES.FVN_HandlingUnitPhase1Control'',N''U'') IS NOT NULL AND (SELECT COUNT(*) FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1)=1 AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus<>''PREPARING'') THEN 0 ELSE 1 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'G60304_BASE_OBJECTS','GATE',N'Đủ bảng/procedure nền (số đối tượng còn thiếu) (60304)',N'SELECT @c=COUNT(*) FROM (VALUES(N''MES.FVN_ComponentReceiptLine'',N''U''),(N''MES.FVN_ComponentLot'',N''U''),(N''MES.FVN_HandlingUnit'',N''U''),(N''MES.FVN_HandlingUnitContent'',N''U''),(N''MES.FVN_HandlingUnitLifecycle'',N''U''),(N''MES.FVN_HandlingUnitLifecycleTransition'',N''U''),(N''MES.FVN_HandlingUnitLabelPrint'',N''U''),(N''MES.usp_FVN_HandlingUnit_Transition'',N''P''),(N''MES.usp_FVN_ComponentLot_SyncTemHandlingUnit'',N''P''),(N''MES.usp_FVN_ComponentReceipt_Post'',N''P'')) v(n,t) WHERE OBJECT_ID(v.n,v.t) IS NULL;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'G60305_HU_CONTENT_SINGLE_LOT','GATE',N'Không HU nào có nhiều dòng content (số HU vi phạm) (60305)',N'SELECT @c=COUNT_BIG(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) d;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'G60306_RECEIPT_POST_CONTRACT','GATE',N'Receipt_Post đã có @LabelTemplateCode, @LabelTemplateVersion và truyền @ReceiptLineId=@ReceiptLineId vào helper (60306)',N'SELECT @c=CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N''MES.usp_FVN_ComponentReceipt_Post'',N''P'') AND name=N''@LabelTemplateCode'') AND EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N''MES.usp_FVN_ComponentReceipt_Post'',N''P'') AND name=N''@LabelTemplateVersion'') AND OBJECT_DEFINITION(OBJECT_ID(N''MES.usp_FVN_ComponentReceipt_Post'',N''P'')) LIKE N''%@ReceiptLineId=@ReceiptLineId%'' THEN 0 ELSE 1 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'G60307_ALLOCATION_SHAPE','GATE',N'Nếu bảng Allocation đã tồn tại thì đủ cột (số cột thiếu); chưa tồn tại thì 303 sẽ tạo (60307)',N'SELECT @c=CASE WHEN OBJECT_ID(N''MES.FVN_ComponentReceiptHandlingUnitAllocation'',N''U'') IS NULL THEN 0 ELSE (SELECT COUNT(*) FROM (VALUES(N''AllocationId''),(N''ComponentReceiptLineId''),(N''ComponentLotId''),(N''SourceHandlingUnitId''),(N''ReceivedHandlingUnitId''),(N''LabelPrintId''),(N''ReceivedQty''),(N''RemainingBeforeQty''),(N''RemainingAfterQty''),(N''SplitMode''),(N''CreatedAtUtc''),(N''CreatedBy'')) v(n) WHERE COL_LENGTH(N''MES.FVN_ComponentReceiptHandlingUnitAllocation'',v.n) IS NULL) END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'G60308_RECEIPT_COLUMN_TYPES','GATE',N'Cột ReceivedHandlingUnitId/ReceivedLabelPrintId (nếu đã có) phải bigint NULL (60308)',N'SELECT @c=COUNT(*) FROM sys.columns WHERE object_id=OBJECT_ID(N''MES.FVN_ComponentReceiptLine'') AND name IN(N''ReceivedHandlingUnitId'',N''ReceivedLabelPrintId'') AND (TYPE_NAME(user_type_id)<>''bigint'' OR is_nullable<>1);');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'I_RECEIPT_HU_COLUMN','INFO',N'Cột ComponentReceiptLine.ReceivedHandlingUnitId',N'SELECT @c=CASE WHEN COL_LENGTH(N''MES.FVN_ComponentReceiptLine'',N''ReceivedHandlingUnitId'') IS NULL THEN 1 ELSE 0 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'I_RECEIPT_LABEL_COLUMN','INFO',N'Cột ComponentReceiptLine.ReceivedLabelPrintId',N'SELECT @c=CASE WHEN COL_LENGTH(N''MES.FVN_ComponentReceiptLine'',N''ReceivedLabelPrintId'') IS NULL THEN 1 ELSE 0 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'I_ALLOCATION_TABLE','INFO',N'Bảng FVN_ComponentReceiptHandlingUnitAllocation',N'SELECT @c=CASE WHEN OBJECT_ID(N''MES.FVN_ComponentReceiptHandlingUnitAllocation'',N''U'') IS NULL THEN 1 ELSE 0 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'I_RECEIPT_HU_TRIGGER','INFO',N'Trigger tr_FVN_ComponentReceiptLine_HULifecycle',N'SELECT @c=CASE WHEN OBJECT_ID(N''MES.tr_FVN_ComponentReceiptLine_HULifecycle'',N''TR'') IS NULL THEN 1 ELSE 0 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'I_ALLOCATION_APPEND_ONLY_TRIGGER','INFO',N'Trigger tr_FVN_ComponentReceiptHUAllocation_AppendOnly',N'SELECT @c=CASE WHEN OBJECT_ID(N''MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly'',N''TR'') IS NULL THEN 1 ELSE 0 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'I_HELPER_RECEIPT_LINE_PARAMETER','INFO',N'Helper SyncTemHandlingUnit có @ReceiptLineId',N'SELECT @c=CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N''MES.usp_FVN_ComponentLot_SyncTemHandlingUnit'',N''P'') AND name=N''@ReceiptLineId'') THEN 0 ELSE 1 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'I_HELPER_LABEL_TEMPLATE_PARAMETER','INFO',N'Helper SyncTemHandlingUnit có @LabelTemplateCode',N'SELECT @c=CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N''MES.usp_FVN_ComponentLot_SyncTemHandlingUnit'',N''P'') AND name=N''@LabelTemplateCode'') THEN 0 ELSE 1 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'I_DELIVERY_ALLOW_PARTIAL','INFO',N'Delivery_Confirm truyền @AllowPartial (phần 300 đã áp dụng)',N'SELECT @c=CASE WHEN EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N''MES.usp_FVN_Delivery_Confirm'',N''P'') AND name=N''@AllowPartial'') AND OBJECT_DEFINITION(OBJECT_ID(N''MES.usp_FVN_Delivery_Confirm'',N''P'')) LIKE N''%@AllowPartial=@AllowPartial%'' THEN 0 ELSE 1 END;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'I_OPERATION_POST_LABEL_GATE','INFO',N'Operation_Post có cổng in tem 59954 (phần 300 đã áp dụng)',N'SELECT @c=CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N''MES.usp_FVN_HandlingUnitOperation_Post'',N''P'')) LIKE N''%59954%'' AND OBJECT_DEFINITION(OBJECT_ID(N''MES.usp_FVN_HandlingUnitOperation_Post'',N''P'')) LIKE N''%FVN_HU_OPERATION_POST%'' THEN 0 ELSE 1 END;');

DECLARE @R TABLE(Seq int PRIMARY KEY, Code nvarchar(60), Kind varchar(6), Descr nvarchar(300), Cnt bigint NULL, Status varchar(12) NOT NULL, Note nvarchar(500) NULL);
DECLARE @i int=1,@n int=(SELECT COUNT(*) FROM @C),@code nvarchar(60),@kind varchar(6),@descr nvarchar(300),@stmt nvarchar(max),@cnt bigint;
WHILE @i<=@n
BEGIN
    SELECT @code=Code,@kind=Kind,@descr=Descr,@stmt=Stmt FROM @C WHERE Seq=@i;
    SET @cnt=NULL;
    BEGIN TRY
        EXEC sys.sp_executesql @stmt,N'@c bigint OUTPUT',@c=@cnt OUTPUT;
        INSERT @R(Seq,Code,Kind,Descr,Cnt,Status)
        VALUES(@i,@code,@kind,@descr,@cnt,
               CASE WHEN @kind='GATE' THEN CASE WHEN ISNULL(@cnt,1)=0 THEN 'OK' ELSE 'BLOCKER' END
                    ELSE CASE WHEN ISNULL(@cnt,1)=0 THEN 'PRESENT' ELSE 'MISSING' END END);
    END TRY
    BEGIN CATCH
        INSERT @R(Seq,Code,Kind,Descr,Cnt,Status,Note)
        VALUES(@i,@code,@kind,@descr,NULL,'ERROR',LEFT(ERROR_MESSAGE(),500));
    END CATCH;
    SET @i=@i+1;
END;

SELECT Seq,Code,Kind,Status,Cnt AS ViolationOrMissingCount,Descr,Note FROM @R ORDER BY Seq;

DECLARE @bad int=(SELECT COUNT(*) FROM @R WHERE Kind='GATE' AND Status<>'OK');
DECLARE @list nvarchar(max)=STUFF((SELECT N', '+Code FROM @R WHERE Kind='GATE' AND Status<>'OK' ORDER BY Seq FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,2,N'');
SELECT N'VERDICT' AS Item,
       CASE WHEN @bad=0 THEN 'CAN_RUN_303=YES' ELSE 'CAN_RUN_303=NO' END AS Result,
       ISNULL(@list,N'Không có GATE nào chặn; chạy 303 rồi chạy lại script này: mọi dòng INFO phải PRESENT.') AS BlockingGates;
