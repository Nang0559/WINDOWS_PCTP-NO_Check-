/* Rollback 415: remove the trim call from Delivery_Confirm, then drop the procedure.
   FVN_SlotLot rows already trimmed stay as they are (they match MES on-hand). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68310,N'Rollback 415 is restricted to FVN_PCTP.',1;
BEGIN TRANSACTION;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')),
        @Call nvarchar(200)=N'EXEC dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId=@DeliverySessionId;',@P int,@Q int;
IF CHARINDEX(@Call,@Def)>0
BEGIN
    SET @Def=REPLACE(@Def,@Call,N'');
    SET @P=CHARINDEX(N'CREATE',@Def);
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4)=N'PROC' BREAK;
        SET @P=CHARINDEX(N'CREATE',@Def,@P+6);
    END;
    IF @P>0 SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
IF OBJECT_ID(N'dbo.usp_FVN_SlotLot_TrimAfterDelivery',N'P') IS NOT NULL
    DROP PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='415';
COMMIT TRANSACTION;
GO
