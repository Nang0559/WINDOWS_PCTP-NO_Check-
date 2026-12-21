using System;

namespace PCTP.Shared.Labels
{
    /// <summary>Pure page-count contract for fixed-capacity label sheets.</summary>
    public static class LabelSheetPagination
    {
        public static int PageCount(int labelCount, int labelsPerPage)
        {
            if (labelCount < 0) throw new ArgumentOutOfRangeException(nameof(labelCount));
            if (labelsPerPage <= 0) throw new ArgumentOutOfRangeException(nameof(labelsPerPage));
            return labelCount / labelsPerPage + (labelCount % labelsPerPage == 0 ? 0 : 1);
        }
    }
}
