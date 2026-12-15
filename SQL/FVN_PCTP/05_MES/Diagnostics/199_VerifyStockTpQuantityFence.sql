/*
 Kiem chung migration 199 tren BAN SAO (chay SAU khi ap 199). Chay trong FVN_PCTP. NOT EXECUTED: viet tu doc code.
 Moi buoc ghi vao dbo.FVN_STOCKTP nam trong transaction va luon ROLLBACK; khong de lai du lieu.
 Luu y: trigger chi no khi UPDATE cham it nhat mot dong. Bang rong => cac buoc test tra INCONCLUSIVE (khong phai PASS).
 Phan 1 tra loi cau hoi con ngo: ten tran "STOCKTP" trong BulkStockSlotRepository / PhieuKhoRepository tro vao doi tuong nao?
*/
SET NOCOUNT ON; SET XACT_ABORT OFF;
IF DB_NAME() <> N'FVN_PCTP' THROW 59210, 'Run only in FVN_PCTP.', 1;

-- 1. Ten tran STOCKTP / SlotLot tro vao dau (neu NULL: ma C# se loi "Invalid object name" tren DB nay)
SELECT N'STOCKTP' AS BareName, OBJECT_ID(N'dbo.STOCKTP') AS ObjectId,
       (SELECT o.type_desc FROM sys.objects o WHERE o.object_id = OBJECT_ID(N'dbo.STOCKTP')) AS ObjectType,
       (SELECT s.base_object_name FROM sys.synonyms s WHERE s.name = N'STOCKTP') AS SynonymTarget
UNION ALL
SELECT N'SlotLot', OBJECT_ID(N'dbo.SlotLot'),
       (SELECT o.type_desc FROM sys.objects o WHERE o.object_id = OBJECT_ID(N'dbo.SlotLot')),
       (SELECT s.base_object_name FROM sys.synonyms s WHERE s.name = N'SlotLot');

-- 2. Trigger co mat va dang bat
SELECT t.name AS TriggerName, t.is_disabled
FROM sys.triggers t WHERE t.name = N'TR_FVN_STOCKTP_NoQuantityWrite' AND t.parent_id = OBJECT_ID(N'dbo.FVN_STOCKTP');

-- 3. Kiem tra hanh vi
DECLARE @r TABLE (Step nvarchar(80), Expected nvarchar(40), Outcome nvarchar(200));
IF NOT EXISTS (SELECT 1 FROM dbo.FVN_STOCKTP)
BEGIN
    INSERT @r VALUES (N'all', N'-', N'INCONCLUSIVE: dbo.FVN_STOCKTP is empty, the trigger cannot fire. Seed one valid row (Site, IFS part, MaterialLot) and rerun.');
END
ELSE
BEGIN
    DECLARE @err int, @msg nvarchar(200);

    -- A. Doi SLCONLAI sang gia tri khac: phai loi 59110
    SET @err = 0;
    BEGIN TRAN;
    BEGIN TRY UPDATE TOP (1) dbo.FVN_STOCKTP SET SLCONLAI = ISNULL(SLCONLAI,0) + 1; END TRY
    BEGIN CATCH SET @err = ERROR_NUMBER(); END CATCH;
    IF @@TRANCOUNT > 0 ROLLBACK;
    INSERT @r VALUES (N'A: SLCONLAI + 1', N'error 59110',
        CASE WHEN @err = 59110 THEN N'PASS' WHEN @err = 0 THEN N'FAIL: update succeeded' ELSE N'FAIL: error ' + CONVERT(nvarchar(20), @err) END);

    -- B. Cot so dang ky nhap: phai thanh cong
    SET @err = 0;
    BEGIN TRAN;
    BEGIN TRY UPDATE TOP (1) dbo.FVN_STOCKTP SET SLNHAP = SLNHAP; END TRY
    BEGIN CATCH SET @err = ERROR_NUMBER(); END CATCH;
    IF @@TRANCOUNT > 0 ROLLBACK;
    INSERT @r VALUES (N'B: SLNHAP = SLNHAP', N'success',
        CASE WHEN @err = 0 THEN N'PASS' ELSE N'FAIL: error ' + CONVERT(nvarchar(20), @err) END);

    -- C. Ghi lai dung gia tri cu cua SLCONLAI: phai thanh cong (khong doi)
    SET @err = 0;
    BEGIN TRAN;
    BEGIN TRY UPDATE TOP (1) dbo.FVN_STOCKTP SET SLCONLAI = SLCONLAI; END TRY
    BEGIN CATCH SET @err = ERROR_NUMBER(); END CATCH;
    IF @@TRANCOUNT > 0 ROLLBACK;
    INSERT @r VALUES (N'C: SLCONLAI = SLCONLAI', N'success',
        CASE WHEN @err = 0 THEN N'PASS' ELSE N'FAIL: error ' + CONVERT(nvarchar(20), @err) END);

    -- D. Cot SLCONLAITMP (YMVN) khong bi chan: phai thanh cong
    SET @err = 0;
    BEGIN TRAN;
    BEGIN TRY UPDATE TOP (1) dbo.FVN_STOCKTP SET SLCONLAITMP = ISNULL(SLCONLAITMP,0); END TRY
    BEGIN CATCH SET @err = ERROR_NUMBER(); END CATCH;
    IF @@TRANCOUNT > 0 ROLLBACK;
    INSERT @r VALUES (N'D: SLCONLAITMP unchanged', N'success',
        CASE WHEN @err = 0 THEN N'PASS' ELSE N'FAIL: error ' + CONVERT(nvarchar(20), @err) END);

    -- E. Loi thoat co kiem soat (session context) cho di tru du lieu: phai thanh cong, roi tra lai trang thai
    SET @err = 0;
    EXEC sys.sp_set_session_context N'FVN_STOCKTP_QTY_UNLOCK', N'1';
    BEGIN TRAN;
    BEGIN TRY UPDATE TOP (1) dbo.FVN_STOCKTP SET SLCONLAI = ISNULL(SLCONLAI,0) + 1; END TRY
    BEGIN CATCH SET @err = ERROR_NUMBER(); END CATCH;
    IF @@TRANCOUNT > 0 ROLLBACK;
    EXEC sys.sp_set_session_context N'FVN_STOCKTP_QTY_UNLOCK', NULL;
    INSERT @r VALUES (N'E: unlock via session context', N'success',
        CASE WHEN @err = 0 THEN N'PASS' ELSE N'FAIL: error ' + CONVERT(nvarchar(20), @err) END);
END;
SELECT Step, Expected, Outcome FROM @r;
