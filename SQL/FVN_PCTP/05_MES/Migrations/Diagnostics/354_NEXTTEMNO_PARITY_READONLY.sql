/* CHỈ ĐỌC (mở giao dịch rồi ROLLBACK vì usp_FVN_Tem_NextTemNo cần giao dịch để lấy khóa).
   So sánh số tem do usp_FVN_Tem_NextTemNo trả với phép tính tham chiếu (bản 349, quét đầy đủ) cho ~300 mã lô,
   gồm mã lô có ký tự đặc biệt của LIKE (% _ [ \). Chạy trước và sau 354: cột Mismatch phải là 0 dòng.
   Sau 354 xem thêm "Include Actual Execution Plan": truy vấn trên FVN_HandlingUnit phải là Index Seek trên UQ_FVN_HandlingUnit_Qr. */
SET NOCOUNT ON;
DECLARE @Site nvarchar(30)=(SELECT TOP(1) SiteCode FROM MES.FVN_HandlingUnit ORDER BY HandlingUnitId DESC);
DECLARE @lots TABLE(LotCode nvarchar(120) PRIMARY KEY);
INSERT @lots SELECT TOP(250) LotNo FROM MES.FVN_ComponentLot GROUP BY LotNo ORDER BY MAX(ComponentLotId) DESC;
INSERT @lots SELECT TOP(50) LotNo FROM MES.FVN_ComponentLot
 WHERE (LotNo LIKE N'%[_]%' OR LotNo LIKE N'%[%]%' OR LotNo LIKE N'%[[]%' OR LotNo LIKE N'%\%')
   AND LotNo NOT IN(SELECT LotCode FROM @lots) GROUP BY LotNo;
DECLARE @res TABLE(LotCode nvarchar(120), ViaProc int, Reference int);
BEGIN TRAN;
DECLARE @lot nvarchar(120),@t int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT LotCode FROM @lots;
OPEN c; FETCH NEXT FROM c INTO @lot;
WHILE @@FETCH_STATUS=0
BEGIN
    EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@Site,@LotCode=@lot,@TemNo=@t OUTPUT;
    DECLARE @maxLot int=ISNULL((SELECT MAX(TemNo) FROM MES.FVN_ComponentLot WHERE LotNo=@lot),0);
    DECLARE @maxHu int=ISNULL((SELECT MAX(TRY_CONVERT(int,SUBSTRING(h.QrPayload,LEN(p.Prefix)+LEN(@lot)+2,20)))
        FROM (VALUES (N'FVN|'),(N'FVN1|'),(N'FVNFG|'),(N'FVNWIP|')) p(Prefix) /* khớp HOTFIX_354A; 380 đã xóa dbo.FVN_QrPrefix */
        JOIN MES.FVN_HandlingUnit h
          ON LEFT(h.QrPayload,LEN(p.Prefix)+LEN(@lot)+1)=p.Prefix+@lot+N'|'),0);
    INSERT @res VALUES(@lot,@t,CASE WHEN @maxLot>@maxHu THEN @maxLot ELSE @maxHu END+1);
    FETCH NEXT FROM c INTO @lot;
END
CLOSE c; DEALLOCATE c;
ROLLBACK;
SELECT COUNT(*) AS LotsChecked, SUM(CASE WHEN ViaProc<>Reference THEN 1 ELSE 0 END) AS Mismatch FROM @res;
SELECT N'Mismatch' AS Section, * FROM @res WHERE ViaProc<>Reference;
