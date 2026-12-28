CREATE TRIGGER MES.trg_FVN_HUOperationLine_LotPlanHold ON MES.FVN_HandlingUnitOperationLine AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Plan bigint;
    SELECT TOP(1) @Plan=k.LotPlanId
    FROM inserted i
    JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=i.OperationId
    JOIN MES.vw_FVN_LotPlanHeldHu k ON k.HandlingUnitId=i.HandlingUnitId
    WHERE i.LineRole='SOURCE' AND o.IdempotencyKey<>N'LOTPLAN-'+CONVERT(nvarchar(20),k.LotPlanId)+N'-MERGE';
    IF @Plan IS NOT NULL
    BEGIN
        DECLARE @m nvarchar(300)=N'Thùng đang được kế hoạch LOT #'+CONVERT(nvarchar(20),@Plan)+N' giữ, không tách/ghép được. Hủy kế hoạch trước.';
        THROW 65762,@m,1;
    END;
END;
