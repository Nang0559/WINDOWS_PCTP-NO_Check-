-- DBA chạy bằng quyền admin. Thử trên DB test trước. Đổi mật khẩu. Chạy lại được.
USE [master];
IF SUSER_ID(N'pctp_ai') IS NULL
    CREATE LOGIN pctp_ai WITH PASSWORD = N'<DOI_MAT_KHAU>';
GO
USE [FVN_PCTP];
IF USER_ID(N'pctp_ai') IS NULL
    CREATE USER pctp_ai FOR LOGIN pctp_ai;
GO
ALTER ROLE db_datareader ADD MEMBER pctp_ai;       -- đọc mọi bảng, view
ALTER ROLE db_denydatawriter ADD MEMBER pctp_ai;   -- chặn INSERT/UPDATE/DELETE
GRANT VIEW DEFINITION TO pctp_ai;                  -- xem code view, procedure
DENY SELECT ON SCHEMA::SEC TO pctp_ai;             -- tài khoản, mật khẩu, phân quyền
GO
-- Kiểm tra: phải thấy SELECT, VIEW DEFINITION; không thấy INSERT, UPDATE, DELETE, EXECUTE, ALTER, CONTROL.
EXECUTE AS USER = N'pctp_ai';
SELECT permission_name FROM sys.fn_my_permissions(NULL, 'DATABASE');
SELECT HAS_PERMS_BY_NAME(N'SEC.UserAccount', 'OBJECT', 'SELECT') AS DocDuocTaiKhoan;  -- phải = 0
REVERT;
GO
