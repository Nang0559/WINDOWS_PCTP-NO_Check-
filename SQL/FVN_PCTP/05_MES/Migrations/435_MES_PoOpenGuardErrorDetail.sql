/* 435 - Lỗi 62910 nêu rõ PO, status, bước INSERT/UPDATE, LOT #tem, SL đã nhận/đặt.
   KHÔNG đổi điều kiện chặn: chỉ thay câu THROW ngay trên định nghĩa đang chạy. Chạy lại được.
   Rollback: Rollback/435_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67180,N'Migration 435 chỉ chạy trong FVN_PCTP.',1;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_PoOpenGuard',N'TR'));
IF @Def IS NULL THROW 67181,N'Thiếu tr_FVN_ComponentReceiptLine_PoOpenGuard (migration 329).',1;
IF CHARINDEX(N'435_BEGIN',@Def)=0
BEGIN
    DECLARE @a int=CHARINDEX(N'THROW 62910',@Def);
    IF @a=0 OR CHARINDEX(N'THROW 62910',@Def,@a+1)>0 OR CHARINDEX(N',1;',@Def,@a)=0
        THROW 67182,N'Định nghĩa trigger khác bản 329; dừng, so sánh thủ công.',1;
    DECLARE @z int=CHARINDEX(N',1;',@Def,@a);
    DECLARE @New nvarchar(max)=N'/* 435_BEGIN */
    BEGIN
        DECLARE @M435 nvarchar(2048);
        SELECT TOP(1) @M435=CONCAT(N''PO '',po.PurchaseOrderNo,N'' không được ghi receipt: status='',po.Status,
            N'', bước='',CASE WHEN d.ComponentReceiptLineId IS NULL THEN N''INSERT'' ELSE N''UPDATE'' END,
            N'', LOT='',c.LotNo,N'' #'',c.TemNo,
            N'', dòng PO đã nhận/đặt='',l.ReceivedQty,N''/'',l.OrderQty,N'', đóng thiếu='',l.ShortClosedQty,N''.'')
        FROM inserted i
        JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=i.ComponentLotId
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
        LEFT JOIN deleted d ON d.ComponentReceiptLineId=i.ComponentReceiptLineId;
        THROW 62910,@M435,1;
    END
    /* 435_END */';
    SET @Def=STUFF(@Def,@a,@z+3-@a,@New);
    DECLARE @p int=1,@q int,@Found int=0;
    WHILE @Found=0
    BEGIN
        SET @p=CHARINDEX(N'CREATE',UPPER(@Def),@p);
        IF @p=0 THROW 67183,N'Không tìm thấy CREATE TRIGGER.',1;
        SET @q=@p+6;
        WHILE SUBSTRING(@Def,@q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @q+=1;
        IF UPPER(SUBSTRING(@Def,@q,4))=N'TRIG' SET @Found=@p; ELSE SET @p+=6;
    END;
    SET @Def=STUFF(@Def,@Found,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
IF CHARINDEX(N'435_BEGIN',OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_PoOpenGuard',N'TR')))=0
    THROW 67184,N'435 chưa vá được trigger; không ghi sổ.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='435')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('435',N'PoOpenGuard error detail');
GO
