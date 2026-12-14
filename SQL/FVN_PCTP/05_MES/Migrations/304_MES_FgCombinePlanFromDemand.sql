/*
 Migration 304: kế hoạch GHÉP LOT thành phẩm lập từ NHU CẦU ĐƠN HÀNG + TỒN FG theo FIFO, KHÔNG cần quét QR trước.

 Nguyên nhân lỗi: MES.usp_FVN_FgCombine_Targets (291) chỉ lấy LOT từ MES.FVN_DeliveryAllocation, mà allocation chỉ có SAU KHI quét tem.
 Ở công đoạn chuẩn bị hàng chưa quét gì nên kế hoạch rỗng: "Không có dòng nào cần ghép LOT (chưa quét tem ...)".

 Luồng đúng: Đơn hàng -> chuẩn bị hàng (kiểm tra ghép: tự động theo FIFO) -> in tem ghép, dán vào thùng -> quét tem giao -> cập nhật kho.

 Thay MES.usp_FVN_FgCombine_Targets (cùng hợp đồng #Lot / #Target; usp_FVN_Delivery_FgCombinePlan và usp_FVN_Delivery_RecordFgLotCombine giữ nguyên):
  1. LOT đã phân bổ (đã quét) như cũ.
  2. Dòng chưa có allocation nhưng đã có chứng từ ghép hiệu lực (không VOID): LOT lấy từ FVN_FgLotCombineLine để dòng vẫn hiện "Đã ghi nhận" trước khi quét.
  3. Dòng chưa có chứng từ: SL còn thiếu = RequiredQty - SL đã phân bổ, chia theo LOT FIFO của thùng FG đang rảnh (vw_FVN_FgCartonBalance.IsFree=1).
     Các dòng cùng mã tồn trong phiên chia tồn theo thứ tự DueAt, DeliverySessionLineId (không cấp trùng một thùng cho hai dòng).
  4. Dòng cần ghép (>= 2 LOT) mà tồn FG rảnh không đủ: thêm LOT giả "(THIẾU TỒN)" với SL thiếu để lưới báo THIẾU và không cho in/ghi nhận dòng đó.
 Không đổi dữ liệu nghiệp vụ; chỉ đổi thủ tục đọc. Cần 291. THROW 62300-62309. SQL Server 2016 RTM. Chưa chạy thử trên SQL Server.
 Rollback: Rollback/304_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62300,N'Migration 304 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='291')
    THROW 62301,N'Cần áp dụng migration 291 trước migration 304.',1;
IF OBJECT_ID(N'MES.usp_FVN_FgCombine_Targets',N'P') IS NULL OR OBJECT_ID(N'MES.vw_FVN_FgCartonBalance',N'V') IS NULL
   OR OBJECT_ID(N'MES.ufn_FVN_FgLotFifoKey',N'FN') IS NULL
    THROW 62302,N'Thiếu usp_FVN_FgCombine_Targets, vw_FVN_FgCartonBalance hoặc ufn_FVN_FgLotFifoKey.',1;
GO
ALTER PROCEDURE MES.usp_FVN_FgCombine_Targets @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    /* Người gọi tạo trước:
       #Lot(LineId bigint,PartNo nvarchar(100),MaterialLotId bigint,LotNo nvarchar(120),NeedQty decimal(19,6),FreeQty decimal(19,6), PRIMARY KEY(LineId,MaterialLotId))
       #Target(LineId bigint PRIMARY KEY,PartNo nvarchar(100),Mh nvarchar(100),Chain nvarchar(1000)) */
    DECLARE @Site nvarchar(30),@SessionStatus varchar(20);
    SELECT @Site=SiteCode,@SessionStatus=SessionStatus FROM MES.FVN_DeliverySession WHERE DeliverySessionId=@DeliverySessionId;

    /* 1. LOT đã phân bổ (đã quét) - như migration 291. */
    INSERT #Lot(LineId,PartNo,MaterialLotId,LotNo,NeedQty,FreeQty)
    SELECT a.DeliverySessionLineId,a.PartNo,a.MaterialLotId,ml.LotNo,SUM(a.AllocatedQty),
           SUM(CASE WHEN s.HandlingUnitId IS NULL THEN a.AllocatedQty ELSE 0 END)
    FROM MES.FVN_DeliveryAllocation a
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=a.MaterialLotId
    LEFT JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId
    WHERE a.DeliverySessionId=@DeliverySessionId AND a.AllocationStatus IN('ALLOCATED','POSTED')
    GROUP BY a.DeliverySessionLineId,a.PartNo,a.MaterialLotId,ml.LotNo;

    /* 2. Dòng chưa quét nhưng đã có chứng từ ghép hiệu lực: giữ nguyên LOT/SL của chứng từ (thùng đã được giữ, không chọn lại). */
    INSERT #Lot(LineId,PartNo,MaterialLotId,LotNo,NeedQty,FreeQty)
    SELECT g.DeliverySessionLineId,g.PartNo,y.MaterialLotId,ml.LotNo,SUM(y.Qty),0
    FROM MES.FVN_FgLotCombine g
    JOIN MES.FVN_FgLotCombineLine y ON y.FgLotCombineId=g.FgLotCombineId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=y.MaterialLotId
    WHERE g.DeliverySessionId=@DeliverySessionId AND g.Status<>'VOID'
      AND NOT EXISTS(SELECT 1 FROM #Lot x WHERE x.LineId=g.DeliverySessionLineId)
    GROUP BY g.DeliverySessionLineId,g.PartNo,y.MaterialLotId,ml.LotNo;

    /* 3. Kế hoạch theo nhu cầu: SL còn thiếu của dòng chia theo LOT FIFO của thùng FG đang rảnh. */
    IF @Site IS NOT NULL AND @SessionStatus IN('OPEN','PREPARING','CONFIRMED')
    BEGIN
        CREATE TABLE #Dem(LineId bigint NOT NULL PRIMARY KEY,PartNo nvarchar(100) NOT NULL,Need decimal(19,6) NOT NULL,CumEnd decimal(19,6) NOT NULL);
        CREATE TABLE #Stock(PartNo nvarchar(100) NOT NULL,MaterialLotId bigint NOT NULL,LotNo nvarchar(120) NOT NULL,Qty decimal(19,6) NOT NULL,
                            CumEnd decimal(19,6) NOT NULL,PRIMARY KEY(PartNo,MaterialLotId));
        CREATE TABLE #Plan(LineId bigint NOT NULL,PartNo nvarchar(100) NOT NULL,MaterialLotId bigint NOT NULL,LotNo nvarchar(120) NOT NULL,
                           Qty decimal(19,6) NOT NULL,PRIMARY KEY(LineId,MaterialLotId));

        ;WITH L AS
        (
            SELECT l.DeliverySessionLineId AS LineId,l.FactoryPartNo AS PartNo,l.DueAt,
                   l.RequiredQty-ISNULL(al.Qty,0) AS Need
            FROM MES.FVN_DeliverySessionLine l
            OUTER APPLY(SELECT SUM(a.AllocatedQty) AS Qty FROM MES.FVN_DeliveryAllocation a
                        WHERE a.DeliverySessionLineId=l.DeliverySessionLineId AND a.AllocationStatus IN('ALLOCATED','POSTED')) al
            WHERE l.DeliverySessionId=@DeliverySessionId
              AND l.LineStatus IN('OPEN','ALLOCATED','PARTIAL')
              AND NULLIF(LTRIM(RTRIM(l.FactoryPartNo)),N'') IS NOT NULL
              AND NOT EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine g WHERE g.DeliverySessionLineId=l.DeliverySessionLineId AND g.Status<>'VOID')
        )
        INSERT #Dem(LineId,PartNo,Need,CumEnd)
        SELECT LineId,PartNo,Need,SUM(Need) OVER(PARTITION BY PartNo ORDER BY DueAt,LineId ROWS UNBOUNDED PRECEDING)
        FROM L WHERE Need>0;

        IF EXISTS(SELECT 1 FROM #Dem)
        BEGIN
            ;WITH S AS
            (
                SELECT b.PartNo,b.MaterialLotId,ml.LotNo,SUM(b.EffectiveQty) AS Qty,MES.ufn_FVN_FgLotFifoKey(ml.LotNo) AS FifoKey
                FROM MES.vw_FVN_FgCartonBalance b
                JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=b.MaterialLotId
                WHERE b.SiteCode=@Site AND b.IsFree=1 AND b.EffectiveQty>0
                  AND b.PartNo IN(SELECT PartNo FROM #Dem)
                GROUP BY b.PartNo,b.MaterialLotId,ml.LotNo
            )
            INSERT #Stock(PartNo,MaterialLotId,LotNo,Qty,CumEnd)
            SELECT PartNo,MaterialLotId,LotNo,Qty,
                   SUM(Qty) OVER(PARTITION BY PartNo ORDER BY FifoKey,MaterialLotId ROWS UNBOUNDED PRECEDING)
            FROM S;

            /* Phần giao nhau của hai đoạn [CumEnd-Need, CumEnd) của dòng và [CumEnd-Qty, CumEnd) của LOT. */
            INSERT #Plan(LineId,PartNo,MaterialLotId,LotNo,Qty)
            SELECT d.LineId,d.PartNo,s.MaterialLotId,s.LotNo,x.Overlap
            FROM #Dem d
            JOIN #Stock s ON s.PartNo=d.PartNo
            CROSS APPLY(SELECT (CASE WHEN d.CumEnd<s.CumEnd THEN d.CumEnd ELSE s.CumEnd END)
                              -(CASE WHEN d.CumEnd-d.Need>s.CumEnd-s.Qty THEN d.CumEnd-d.Need ELSE s.CumEnd-s.Qty END) AS Overlap) x
            WHERE x.Overlap>0;

            /* Gộp vào #Lot: LOT đã có (một phần đã quét) cộng thêm; LOT mới thì thêm dòng. */
            UPDATE l SET NeedQty=l.NeedQty+p.Qty,FreeQty=l.FreeQty+p.Qty
            FROM #Lot l JOIN #Plan p ON p.LineId=l.LineId AND p.MaterialLotId=l.MaterialLotId;
            INSERT #Lot(LineId,PartNo,MaterialLotId,LotNo,NeedQty,FreeQty)
            SELECT p.LineId,p.PartNo,p.MaterialLotId,p.LotNo,p.Qty,p.Qty
            FROM #Plan p WHERE NOT EXISTS(SELECT 1 FROM #Lot l WHERE l.LineId=p.LineId AND l.MaterialLotId=p.MaterialLotId);

            /* 4. Dòng thật sự cần ghép (>= 2 LOT) nhưng tồn rảnh không đủ: LOT giả để lưới báo THIẾU (không in được). */
            INSERT #Lot(LineId,PartNo,MaterialLotId,LotNo,NeedQty,FreeQty)
            SELECT d.LineId,d.PartNo,-d.LineId,N'(THIẾU TỒN)',d.Need-ISNULL(pl.Qty,0),d.Need-ISNULL(pl.Qty,0)
            FROM #Dem d
            OUTER APPLY(SELECT SUM(Qty) AS Qty FROM #Plan p WHERE p.LineId=d.LineId) pl
            WHERE d.Need-ISNULL(pl.Qty,0)>0
              AND (SELECT COUNT(*) FROM #Lot l WHERE l.LineId=d.LineId)>=2;
        END;
    END;

    INSERT #Target(LineId,PartNo,Mh,Chain)
    SELECT l.DeliverySessionLineId,MAX(x.PartNo),ISNULL(NULLIF(l.FactoryPartNo,N''),l.CustomerPartNo),
           STUFF((SELECT N','+y.LotNo+N'-'+CONVERT(nvarchar(20),CONVERT(bigint,ROUND(y.NeedQty,0))) FROM #Lot y WHERE y.LineId=l.DeliverySessionLineId
                  ORDER BY y.LotNo FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,1,N'')
    FROM MES.FVN_DeliverySessionLine l JOIN #Lot x ON x.LineId=l.DeliverySessionLineId
    WHERE l.DeliverySessionId=@DeliverySessionId
    GROUP BY l.DeliverySessionLineId,ISNULL(NULLIF(l.FactoryPartNo,N''),l.CustomerPartNo)
    HAVING COUNT(*)>1;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='304')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('304',N'FG combine plan from order demand and FIFO stock before scanning');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='304';
GO
