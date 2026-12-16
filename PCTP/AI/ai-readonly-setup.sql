-- DBA chạy trên FVN_PCTP (thử ở DB test trước). Đổi mật khẩu.
CREATE SCHEMA ai AUTHORIZATION dbo;
GO
CREATE VIEW ai.TonThanhPham AS
    SELECT * FROM dbo.vFVN_STOCKTP
    WHERE SiteCode = CAST(SESSION_CONTEXT(N'SiteCode') AS nvarchar(30));
GO
CREATE LOGIN pctp_ai WITH PASSWORD = N'<DOI_MAT_KHAU>';
CREATE USER pctp_ai FOR LOGIN pctp_ai;
GRANT SELECT ON SCHEMA::ai TO pctp_ai;
-- Thêm view khác (PO, xuất kho, sản xuất, QC) vào schema ai theo cùng mẫu lọc Site.
