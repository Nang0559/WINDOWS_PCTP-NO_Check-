/*
 Re-phan loai nhu cau linh kien da sinh cho TAT CA plan line cua mot Site (migration 195). Chay trong FVN_PCTP.
 @Apply = 0: chi xem truoc. @Apply = 1: ap dung cho cac dong khong bi chan (xem cot Action).
*/
SET NOCOUNT ON;
DECLARE @Site nvarchar(30) = N'VN2W', @Apply bit = 0, @Actor nvarchar(100) = SUSER_SNAME();
DECLARE @Out TABLE (ProductionPlanLineId bigint, ComponentDemandId bigint, ComponentPartNo nvarchar(100), OldSupplyMode varchar(4),
                    NewSupplyMode varchar(4), NewSourceAreaCode varchar(8) NULL, Action varchar(40), Applied bit);
DECLARE @Id bigint;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT DISTINCT h.ProductionPlanLineId FROM MES.FVN_ComponentDemandHeader h WHERE h.SiteCode = @Site AND h.Status <> 'CANCELLED';
OPEN c; FETCH NEXT FROM c INTO @Id;
WHILE @@FETCH_STATUS = 0
BEGIN
    INSERT @Out EXEC MES.usp_FVN_ComponentDemand_Reclassify @ProductionPlanLineId = @Id, @ActorCode = @Actor, @Apply = @Apply;
    FETCH NEXT FROM c INTO @Id;
END;
CLOSE c; DEALLOCATE c;
SELECT Action, COUNT(*) AS Lines FROM @Out GROUP BY Action ORDER BY Action;
SELECT * FROM @Out WHERE Action <> 'UNCHANGED' ORDER BY ProductionPlanLineId, ComponentPartNo;
