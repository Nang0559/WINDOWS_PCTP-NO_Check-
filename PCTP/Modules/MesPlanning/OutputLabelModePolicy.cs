using System;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Kết quả chọn kiểu in tem của một dòng phân chia thành phẩm.
    /// </summary>
    public sealed class OutputLabelModeResult
    {
        /// <summary>FULL | CARTON | SINGLE. Rỗng khi <see cref="Error"/> có giá trị.</summary>
        public string Mode { get; set; }
        /// <summary>Thông báo lỗi bắt buộc dừng (thiếu quy cách thùng); null khi hợp lệ.</summary>
        public string Error { get; set; }
        /// <summary>True khi người dùng muốn in tem palet nhưng đích nhận không có quy cách palet nên chỉ in tem thùng.</summary>
        public bool PalletDisabledByMissingSpec { get; set; }
    }

    /// <summary>
    /// Quy tắc tem thành phẩm: có quy cách palet (SL / palet &gt; 0) thì được in tem palet (FULL: palet + thùng, SINGLE: 1 tem palet);
    /// không có quy cách palet thì chỉ sinh tem thùng (CARTON). Quy cách thùng vẫn bắt buộc.
    /// Cùng quy tắc với SQL: migration 391 chọn mode, migration 393 giữ QtyPerPallet NULL và tạo carton-only HU.
    /// </summary>
    public static class OutputLabelModePolicy
    {
        public const string Full = "FULL";
        public const string Carton = "CARTON";
        public const string Single = "SINGLE";

        public const string MissingCartonSpecMessage =
            "Mã hàng chưa có quy cách thùng (SL / thùng) cho đích nhận này nên chưa thể phân chia.";
        public const string NoPalletSpecNotice =
            "Đích nhận này không có quy cách palet: chỉ sinh tem thùng, không sinh tem palet.";

        public static bool HasPalletSpec(int? qtyPerPallet)
        {
            return qtyPerPallet.HasValue && qtyPerPallet.Value > 0;
        }

        /// <param name="requestedMode">Kiểu người dùng chọn trên màn hình: FULL, CARTON hoặc SINGLE (rỗng = FULL).</param>
        public static OutputLabelModeResult Resolve(string requestedMode, int qtyPerCarton, int? qtyPerPallet)
        {
            if (qtyPerCarton <= 0)
                return new OutputLabelModeResult { Mode = string.Empty, Error = MissingCartonSpecMessage };

            string requested = string.IsNullOrWhiteSpace(requestedMode) ? Full : requestedMode.Trim().ToUpperInvariant();
            if (requested != Full && requested != Carton && requested != Single)
                return new OutputLabelModeResult { Mode = string.Empty, Error = "Kiểu in tem không hợp lệ: " + requestedMode };

            if (!HasPalletSpec(qtyPerPallet))
                return new OutputLabelModeResult
                {
                    Mode = Carton,
                    PalletDisabledByMissingSpec = requested != Carton
                };

            return new OutputLabelModeResult { Mode = requested };
        }
    }
}
