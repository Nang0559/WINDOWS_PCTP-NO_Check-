CREATE PROCEDURE MES.usp_FVN_Stocktake_SetCount
 @StocktakeId bigint,@StocktakeLineId bigint,@CountedQty decimal(19,6),@ActorCode nvarchar(100),@Reason nvarchar(1000)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @CountedQty<0 OR @CountedQty IS NULL THROW 58420,N'Số lượng kiểm đếm phải >= 0.',1;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58421,N'ActorCode là bắt buộc.',1;
 SET @ActorCode=LTRIM(RTRIM(@ActorCode));
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 DECLARE @Applied int=0,@Msg nvarchar(400);
 CREATE TABLE #CountInput(StocktakeLineId bigint NOT NULL PRIMARY KEY,Qty decimal(19,6) NOT NULL,Note nvarchar(1000) NULL);
 CREATE TABLE #CountRejected(StocktakeLineId bigint NOT NULL,ErrorCode int NOT NULL,Message nvarchar(400) NOT NULL);
 BEGIN TRY
  BEGIN TRANSACTION;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING')
   THROW 58422,N'Đợt kiểm kê không ở trạng thái COUNTING.',1;
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,0;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND StocktakeLineId=@StocktakeLineId AND InventoryTransactionId IS NULL)
   THROW 58423,N'Dòng kiểm kê không tồn tại hoặc đã được ghi sổ.',1;
  INSERT #CountInput(StocktakeLineId,Qty,Note) VALUES(@StocktakeLineId,@CountedQty,NULL);
  EXEC MES.usp_FVN_Stocktake_ApplyCounts @StocktakeId,@ActorCode,'COUNTED',@Reason,@Applied OUTPUT;
  SELECT TOP (1) @Msg=Message FROM #CountRejected;
  IF @Msg IS NOT NULL THROW 58511,@Msg,1;
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
