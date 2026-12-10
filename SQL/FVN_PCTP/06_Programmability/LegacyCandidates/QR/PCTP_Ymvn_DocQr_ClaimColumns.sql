/*
    YMVN (100002) dbo.YMVN_DOCQRCODE: thêm khóa dòng + cột sở hữu để Usp_Qrcode_Take_LotYMVN2405 chạy CLAIM MODE
    (cấp phát riêng từng dòng phiếu, ghi STTBAN/GIO) thay vì LEGACY MODE (mỗi dòng cùng mã nhận TOÀN BỘ LOT => trừ kho gấp đôi).

    Idempotent. Chỉ THÊM cột, không đổi/xóa dữ liệu. Chạy trên bản sao DB trước.
    Lưu ý: một bảng chỉ có tối đa 1 cột timestamp/rowversion. Nếu bảng đã có sẵn cột timestamp tên khác TGLUU, script DỪNG (THROW 51302)
    vì Usp_Qrcode_Take_LotYMVN2405 đọc đúng tên TGLUU.
    Lưu ý: INSERT không liệt kê cột vào bảng này sẽ lỗi sau khi có cột timestamp; code app hiện dùng danh sách cột.
*/
IF OBJECT_ID(N'dbo.YMVN_DOCQRCODE', N'U') IS NULL
    THROW 51301, N'Khong co bang dbo.YMVN_DOCQRCODE tren DB nay.', 1;
GO
IF COL_LENGTH(N'dbo.YMVN_DOCQRCODE', N'TGLUU') IS NULL
BEGIN
    IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.YMVN_DOCQRCODE') AND system_type_id = 189)
        THROW 51302, N'YMVN_DOCQRCODE da co cot timestamp ten khac TGLUU; khong the them TGLUU. Dung lai de xu ly thu cong.', 1;
    ALTER TABLE dbo.YMVN_DOCQRCODE ADD TGLUU timestamp NULL;
END;
GO
IF COL_LENGTH(N'dbo.YMVN_DOCQRCODE', N'STTBAN') IS NULL
    ALTER TABLE dbo.YMVN_DOCQRCODE ADD STTBAN int NULL;
GO
IF COL_LENGTH(N'dbo.YMVN_DOCQRCODE', N'GIO') IS NULL
    ALTER TABLE dbo.YMVN_DOCQRCODE ADD GIO nvarchar(50) NULL;
GO
SELECT c.name, TYPE_NAME(c.system_type_id) AS type_name, c.max_length, c.is_nullable
FROM sys.columns c
WHERE c.object_id = OBJECT_ID(N'dbo.YMVN_DOCQRCODE') AND c.name IN (N'TGLUU', N'STTBAN', N'GIO');
GO
