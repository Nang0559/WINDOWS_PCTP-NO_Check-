/*
    FVN_PCTP - DEV: CHỈ XÓA NGHIỆP VỤ LINH KIỆN (PO, nhận hàng, tem/HU, tồn, cấp phát, kế hoạch LOT). Tất cả Site.
    Giữ: thành phẩm, sản xuất, quy cách đóng gói, vị trí kho, danh mục, IFS, SEC, bộ đếm số LOT.
    - Mặc định chỉ XEM TRƯỚC. Đặt @ExecuteReset=1 cùng @ConfirmServer và @NoTransactionAfterUtc để xóa.
    - Dừng trước khi xóa nếu còn bảng ngoài danh sách đang tham chiếu lot/HU/giao dịch linh kiện.
    - Toàn bộ nằm trong 1 transaction; lỗi ở đâu cũng hoàn tác hết.
    CHƯA chạy thử trên SQL Server. BACKUP database trước, dừng ứng dụng và job trước khi chạy.
*/
USE [FVN_PCTP];
GO
SET NOCOUNT ON; SET XACT_ABORT ON;
SET ANSI_NULLS ON; SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON; SET QUOTED_IDENTIFIER ON; SET NUMERIC_ROUNDABORT OFF;

DECLARE @ExecuteReset bit = 0;                      -- 0 = xem trước
DECLARE @ConfirmServer sysname = NULL;              -- gõ đúng @@SERVERNAME
DECLARE @NoTransactionAfterUtc datetime2(3) = NULL; -- giờ giao dịch test cuối cùng (UTC)

IF DB_NAME()<>N'FVN_PCTP' THROW 51100,N'Sai database.',1;
IF @@TRANCOUNT<>0 THROW 51101,N'Chạy ngoài transaction.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_DataHold WHERE HoldStatus='ACTIVE') THROW 51102,N'Đang có data hold ACTIVE.',1;

IF OBJECT_ID('tempdb..#L') IS NOT NULL DROP TABLE #L;
IF OBJECT_ID('tempdb..#H') IS NOT NULL DROP TABLE #H;
IF OBJECT_ID('tempdb..#T') IS NOT NULL DROP TABLE #T;
IF OBJECT_ID('tempdb..#Sm') IS NOT NULL DROP TABLE #Sm;
IF OBJECT_ID('tempdb..#Op') IS NOT NULL DROP TABLE #Op;
IF OBJECT_ID('tempdb..#Del') IS NOT NULL DROP TABLE #Del;
IF OBJECT_ID('tempdb..#Block') IS NOT NULL DROP TABLE #Block;

/* 1. Phạm vi: lot, HU, giao dịch của linh kiện. */
CREATE TABLE #L(Id bigint PRIMARY KEY);
INSERT #L SELECT MaterialLotId FROM MES.FVN_ComponentLot WHERE MaterialLotId IS NOT NULL
          UNION SELECT MaterialLotId FROM MES.FVN_ComponentReceiptLine WHERE MaterialLotId IS NOT NULL;

CREATE TABLE #H(Id bigint PRIMARY KEY);
INSERT #H
SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent WHERE MaterialLotId IN(SELECT Id FROM #L)
UNION SELECT SourceHandlingUnitId FROM MES.FVN_ComponentReceiptHandlingUnitAllocation WHERE SourceHandlingUnitId IS NOT NULL
UNION SELECT ReceivedHandlingUnitId FROM MES.FVN_ComponentReceiptHandlingUnitAllocation WHERE ReceivedHandlingUnitId IS NOT NULL
UNION SELECT h.HandlingUnitId FROM MES.FVN_HandlingUnit h JOIN MES.FVN_ComponentLot c ON c.QrPayload=h.QrPayload AND c.SiteCode=h.SiteCode;

CREATE TABLE #T(Id bigint PRIMARY KEY);
INSERT #T SELECT InventoryTransactionId FROM MES.FVN_InventoryTransaction WHERE MaterialLotId IN(SELECT Id FROM #L);

CREATE TABLE #Sm(Id bigint PRIMARY KEY);
INSERT #Sm SELECT DISTINCT SplitMergeId FROM MES.FVN_HandlingUnitSplitMergeLine WHERE HandlingUnitId IN(SELECT Id FROM #H);
CREATE TABLE #Op(Id bigint PRIMARY KEY);
INSERT #Op SELECT DISTINCT OperationId FROM MES.FVN_HandlingUnitOperationLine WHERE HandlingUnitId IN(SELECT Id FROM #H);

IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId IN(SELECT Id FROM #H) AND MaterialLotId NOT IN(SELECT Id FROM #L))
    THROW 51103,N'Có thùng chứa lẫn lot không phải linh kiện. Không xóa gì.',1;

/* 2. Bảng và điều kiện xóa. Where NULL = xóa hết bảng. */
CREATE TABLE #Del(Tbl sysname PRIMARY KEY, Pred nvarchar(max) NULL, Cnt bigint NULL);
INSERT #Del(Tbl) SELECT N'MES.'+name FROM sys.tables
WHERE schema_id=SCHEMA_ID(N'MES')
  AND (name LIKE N'FVN[_]Component%' OR name LIKE N'FVN[_]WhComponentVoucher%' OR name LIKE N'FVN[_]ManualComponentDemand%')
  AND name<>N'FVN_ComponentPackSpec';

INSERT #Del(Tbl,Pred) VALUES
(N'MES.FVN_LotPlanScan',N'LotPlanId IN(SELECT LotPlanId FROM MES.FVN_LotPlan WHERE Kind=''COMPONENT'')'),
(N'MES.FVN_LotPlanLine',N'LotPlanId IN(SELECT LotPlanId FROM MES.FVN_LotPlan WHERE Kind=''COMPONENT'')'),
(N'MES.FVN_LotPlan',N'Kind=''COMPONENT'''),
(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'MultiLotPostId IN(SELECT MultiLotPostId FROM MES.FVN_HandlingUnitMultiLotPosting WHERE HandlingUnitId IN(SELECT Id FROM #H))'),
(N'MES.FVN_HandlingUnitMultiLotPosting',N'HandlingUnitId IN(SELECT Id FROM #H)'),
(N'MES.FVN_HandlingUnitMaterialEvent',N'HandlingUnitId IN(SELECT Id FROM #H) OR MaterialLotId IN(SELECT Id FROM #L)'),
(N'MES.FVN_HandlingUnitLifecycleEvent',N'HandlingUnitId IN(SELECT Id FROM #H)'),
(N'MES.FVN_HandlingUnitLifecycle',N'HandlingUnitId IN(SELECT Id FROM #H)'),
(N'MES.FVN_HandlingUnitLabelPrint',N'HandlingUnitId IN(SELECT Id FROM #H)'),
(N'MES.FVN_HandlingUnitSplitMergeLine',N'SplitMergeId IN(SELECT Id FROM #Sm)'),
(N'MES.FVN_HandlingUnitSplitMerge',N'SplitMergeId IN(SELECT Id FROM #Sm)'),
(N'MES.FVN_HandlingUnitOperationLine',N'OperationId IN(SELECT Id FROM #Op)'),
(N'MES.FVN_HandlingUnitOperation',N'OperationId IN(SELECT Id FROM #Op)'),
(N'MES.FVN_HandlingUnitContent',N'HandlingUnitId IN(SELECT Id FROM #H)'),
(N'MES.FVN_HandlingUnit',N'HandlingUnitId IN(SELECT Id FROM #H)'),
(N'MES.FVN_InventoryBalance',N'MaterialLotId IN(SELECT Id FROM #L)'),
(N'MES.FVN_InventoryTransaction',N'MaterialLotId IN(SELECT Id FROM #L)'),
(N'MES.FVN_LotCodeRegistration',N'MaterialLotId IN(SELECT Id FROM #L)'),
(N'MES.FVN_MaterialLot',N'MaterialLotId IN(SELECT Id FROM #L)');
DELETE #Del WHERE OBJECT_ID(Tbl,N'U') IS NULL;

/* 3. Bảng ngoài danh sách còn trỏ vào dữ liệu sắp xóa (sản xuất, giao hàng, kiểm kê...). */
CREATE TABLE #Block(Tbl nvarchar(300), Col sysname, Rows_ bigint);
DECLARE @t nvarchar(300),@c sysname,@set sysname,@sql nvarchar(max),@n bigint,@pred nvarchar(max);
DECLARE curRef CURSOR LOCAL FAST_FORWARD FOR
    SELECT QUOTENAME(s.name)+N'.'+QUOTENAME(t.name),c.name,
           CASE WHEN c.name LIKE N'%MaterialLotId' THEN N'#L' WHEN c.name LIKE N'%HandlingUnitId' THEN N'#H' ELSE N'#T' END
    FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id JOIN sys.columns c ON c.object_id=t.object_id
    WHERE s.name IN(N'MES',N'dbo') AND t.name NOT LIKE N'%Backup%'
      AND (c.name LIKE N'%MaterialLotId' OR c.name LIKE N'%HandlingUnitId' OR c.name LIKE N'%InventoryTransactionId')
      AND NOT EXISTS(SELECT 1 FROM #Del d WHERE OBJECT_ID(d.Tbl)=t.object_id);
OPEN curRef; FETCH NEXT FROM curRef INTO @t,@c,@set;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @sql=N'SELECT @n=COUNT_BIG(*) FROM '+@t+N' WHERE '+QUOTENAME(@c)+N' IN(SELECT Id FROM '+@set+N')';
    EXEC sys.sp_executesql @sql,N'@n bigint OUTPUT',@n=@n OUTPUT;
    IF @n>0 INSERT #Block VALUES(@t,@c,@n);
    FETCH NEXT FROM curRef INTO @t,@c,@set;
END;
CLOSE curRef; DEALLOCATE curRef;

/* 4. Xem trước. */
DECLARE curCnt CURSOR LOCAL FAST_FORWARD FOR SELECT Tbl,Pred FROM #Del;
OPEN curCnt; FETCH NEXT FROM curCnt INTO @t,@pred;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @sql=N'SELECT @n=COUNT_BIG(*) FROM '+@t+ISNULL(N' WHERE '+@pred,N'');
    EXEC sys.sp_executesql @sql,N'@n bigint OUTPUT',@n=@n OUTPUT;
    UPDATE #Del SET Cnt=@n WHERE Tbl=@t;
    FETCH NEXT FROM curCnt INTO @t,@pred;
END;
CLOSE curCnt; DEALLOCATE curCnt;
SELECT Tbl AS [Bảng],Cnt AS [Số dòng sẽ xóa] FROM #Del ORDER BY Tbl;
SELECT Tbl AS [Bảng đang chặn],Col AS [Cột],Rows_ AS [Số dòng] FROM #Block ORDER BY Tbl;

IF @ExecuteReset=0 BEGIN PRINT N'CHỈ XEM TRƯỚC: chưa xóa gì.'; RETURN; END;
IF EXISTS(SELECT 1 FROM #Block) THROW 51104,N'Còn dữ liệu nơi khác tham chiếu linh kiện (xem bảng chặn). Không xóa gì.',1;
IF @ConfirmServer IS NULL OR @ConfirmServer<>CONVERT(sysname,@@SERVERNAME) THROW 51105,N'@ConfirmServer không khớp.',1;
IF @NoTransactionAfterUtc IS NULL OR EXISTS(SELECT 1 FROM MES.FVN_InventoryTransaction WHERE TransactionAtUtc>@NoTransactionAfterUtc)
    THROW 51106,N'Đặt @NoTransactionAfterUtc; có giao dịch mới hơn có thể là dữ liệu thật.',1;

BEGIN TRANSACTION;
/* Ghi lại đúng những trigger/FK đang bật để tắt rồi bật lại. */
DECLARE @off nvarchar(max)=N'',@on nvarchar(max)=N'';
SELECT @off+=N'DISABLE TRIGGER '+QUOTENAME(OBJECT_SCHEMA_NAME(tr.object_id))+N'.'+QUOTENAME(tr.name)+N' ON '+d.Tbl+N';',
       @on +=N'ENABLE TRIGGER ' +QUOTENAME(OBJECT_SCHEMA_NAME(tr.object_id))+N'.'+QUOTENAME(tr.name)+N' ON '+d.Tbl+N';'
FROM sys.triggers tr JOIN #Del d ON OBJECT_ID(d.Tbl)=tr.parent_id WHERE tr.is_disabled=0;
SELECT @off+=N'ALTER TABLE '+d.Tbl+N' NOCHECK CONSTRAINT '+QUOTENAME(f.name)+N';',
       @on +=N'ALTER TABLE '+d.Tbl+CASE WHEN f.is_not_trusted=0 THEN N' WITH CHECK' ELSE N' WITH NOCHECK' END+N' CHECK CONSTRAINT '+QUOTENAME(f.name)+N';'
FROM sys.foreign_keys f JOIN #Del d ON OBJECT_ID(d.Tbl)=f.parent_object_id WHERE f.is_disabled=0;
EXEC sys.sp_executesql @off;

/* Ô kho đang ghi tồn của lot linh kiện: trả về trống (làm trước khi xóa MaterialLot). */
UPDATE s SET IsOccupied=0,Quantity=0,ItemCode=NULL,LotNo=NULL,ImportDate=NULL,TemCode=NULL,QrData=NULL
FROM dbo.FVN_Slot s
WHERE EXISTS(SELECT 1 FROM MES.FVN_ComponentLot c WHERE c.SiteCode=s.SiteCode AND c.LotNo=s.LotNo AND c.PartNo=s.ItemCode);

/* Bảng có điều kiện dựa vào bảng cha phải xóa trước bảng cha. */
DECLARE curDel CURSOR LOCAL FAST_FORWARD FOR SELECT Tbl,Pred FROM #Del
    ORDER BY CASE WHEN Tbl IN(N'MES.FVN_LotPlan',N'MES.FVN_HandlingUnitMultiLotPosting') THEN 1 ELSE 0 END,Tbl;
OPEN curDel; FETCH NEXT FROM curDel INTO @t,@pred;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @sql=N'DELETE FROM '+@t+ISNULL(N' WHERE '+@pred,N'');
    EXEC sys.sp_executesql @sql;
    FETCH NEXT FROM curDel INTO @t,@pred;
END;
CLOSE curDel; DEALLOCATE curDel;

EXEC sys.sp_executesql @on;   -- WITH CHECK: còn dòng mồ côi thì lỗi và hoàn tác toàn bộ
COMMIT TRANSACTION;
PRINT N'ĐÃ XÓA NGHIỆP VỤ LINH KIỆN.';
