/* 362: proc tách dùng bộ cấp số / QR chung; MERGE chặn cùng LOT và vượt quy cách. Sau 361. Chạy lại được.
   Vá từng dòng đúng như 361; không khớp thì dừng, không sửa gì (XACT_ABORT). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63960,N'Migration 362 chỉ chạy trên FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='362') RETURN;
DECLARE @nl nchar(2)=NCHAR(13)+NCHAR(10);
DECLARE @p TABLE(Id int IDENTITY, Proc_ sysname, Old_ nvarchar(400), New_ nvarchar(max));

/* Linh kiện: số kế tiếp chung + tiền tố đang phát (FVN|) */
DECLARE @next nvarchar(max)=@nl+N'DECLARE @Shared362 int; EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@LotNo,@TemNo=@Shared362 OUTPUT; IF @Shared362>@NextTemNo SET @NextTemNo=@Shared362;';
INSERT @p(Proc_,Old_,New_) VALUES
 (N'MES.usp_FVN_ComponentHU_Split',N'SET @NextTemNo=ISNULL(@NextTemNo,1);',N'SET @NextTemNo=ISNULL(@NextTemNo,1);'+@next),
 (N'MES.usp_FVN_ComponentHU_Split',N'SET @TargetQr=@Prefix+CONVERT(nvarchar(10),@NextTemNo);',
   N'SET @TargetQr=COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix+CONVERT(nvarchar(10),@NextTemNo));'),
 (N'MES.usp_FVN_ComponentHU_SplitMulti',N'SET @NextTemNo = ISNULL(@NextTemNo, 1);',N'SET @NextTemNo = ISNULL(@NextTemNo, 1);'+@next),
 (N'MES.usp_FVN_ComponentHU_SplitMulti',N'SET @TargetQr = @Prefix + CONVERT(nvarchar(10), @NextTemNo);',
   N'SET @TargetQr = COALESCE(MES.ufn_FVN_BuildTemQr(''COMPONENT'',@LotNo,@NextTemNo),@Prefix + CONVERT(nvarchar(10), @NextTemNo));'),
/* Thành phẩm: chỉ đổi khi công tắc FG bật, tắt thì giữ FVN-HU:<GUID> */
 (N'MES.usp_FVN_FgHU_SplitMulti',N'SET @Qr=N''FVN-HU:''+CONVERT(nvarchar(36),@Uid);',
   N'SET @Qr=N''FVN-HU:''+CONVERT(nvarchar(36),@Uid);'+@nl+N'DECLARE @Tem362 int; EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@LotNo,@TemNo=@Tem362 OUTPUT; SET @Qr=COALESCE(MES.ufn_FVN_BuildTemQr(''FG'',@LotNo,@Tem362),@Qr);'),
/* Chặn khi ghi sổ */
 (N'MES.usp_FVN_HandlingUnitOperation_Post',N'IF @type=''MERGE'' AND (@sourceCount<2',
   N'IF @type=''MERGE''
BEGIN
    IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''SOURCE''
              GROUP BY MaterialLotId HAVING COUNT(DISTINCT HandlingUnitId)>1)
        THROW 63962,N''Không ghép hai thùng cùng LOT.'',1;
    DECLARE @Pack362 decimal(19,6);
    SELECT TOP(1) @Pack362=CASE WHEN ml.LotType=''FG''
        THEN (SELECT TOP(1) NULLIF(ic.MinCloseQty,0) FROM dbo.vFVN_PCTP_ItemCatalog ic WHERE ic.SiteCode=ml.SiteCode AND ic.Code=ml.PartNo)
        ELSE (SELECT MAX(s.PackQty) FROM MES.FVN_ComponentPackSpec s WHERE s.SiteCode=ml.SiteCode AND s.PartNo=ml.PartNo AND s.IsActive=1) END
    FROM MES.FVN_HandlingUnitOperationLine l JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=l.MaterialLotId
    WHERE l.OperationId=@OperationId;
    IF @Pack362 IS NULL THROW 63963,N''Mã hàng chưa khai báo quy cách đóng gói nên không thể ghép.'',1;
    /* tổng <= quy cách và lấy thêm > 0 thì thùng đầu chắc chắn chưa đủ quy cách */
    IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''OUTPUT''
              GROUP BY HandlingUnitId HAVING COUNT(DISTINCT MaterialLotId)>1 AND SUM(Quantity)>@Pack362)
        THROW 63964,N''Tổng số lượng thùng ghép vượt quy cách đóng gói.'',1;
END;
IF @type=''MERGE'' AND (@sourceCount<2');

BEGIN TRAN;
DECLARE @proc sysname,@def nvarchar(max),@old nvarchar(400),@new nvarchar(max),@msg nvarchar(300);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Proc_,Old_,New_ FROM @p ORDER BY Id;
OPEN c; FETCH NEXT FROM c INTO @proc,@old,@new;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @def=OBJECT_DEFINITION(OBJECT_ID(@proc,N'P'));
    IF @def IS NULL OR CHARINDEX(@old,@def)=0
    BEGIN
        SET @msg=N'Không khớp đoạn cần vá trong '+@proc; THROW 63961,@msg,1;
    END;
    SET @def=REPLACE(@def,@old,@new);
    SET @def=N'ALTER '+SUBSTRING(@def,CHARINDEX(N'PROCEDURE',@def),LEN(@def));
    EXEC sys.sp_executesql @def;
    FETCH NEXT FROM c INTO @proc,@old,@new;
END;
CLOSE c; DEALLOCATE c;
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('362',N'Tem split shared QR and merge guard');
COMMIT;
GO
