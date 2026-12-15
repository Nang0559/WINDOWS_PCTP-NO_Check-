/* Chẩn đoán migration 242: cho biết đoạn ORDER BY FIFO thật trong dbo.Usp_Qrcode_Update_Stock2405 trên DB này. */
SET NOCOUNT ON;
DECLARE @d nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.Usp_Qrcode_Update_Stock2405',N'P'));
SELECT LEN(@d) AS DefLen,
       CHARINDEX(N'ufn_FVN_FgLotFifoKey',@d)  AS HasFgKey,
       CHARINDEX(N'lotFifo',@d)               AS PosLotFifo,
       CHARINDEX(N'FirstReceiptAtUtc',@d)     AS PosFirstReceipt,
       (LEN(@d)-LEN(REPLACE(@d,N'lotFifo.FifoAtUtc ASC,',N'')))/LEN(N'lotFifo.FifoAtUtc ASC,') AS CntLotFifoAsc;
DECLARE @p int=CHARINDEX(N'ORDER BY',@d,NULLIF(CHARINDEX(N'FifoLot',@d),0));
SELECT SUBSTRING(@d,CASE WHEN @p>200 THEN @p-200 ELSE 1 END,700) AS NearFifoOrderBy;
SELECT MigrationVersion FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('202','209','209B','241','242') ORDER BY 1;
