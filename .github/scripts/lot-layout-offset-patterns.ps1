# Shared by check-lot-layout-offset-growth.ps1 and test-lot-layout-offset-guard.ps1.
# Each pattern flags a NEW hard-coded LOT width/offset: the Gear character (index 12), the 13-character legacy key,
# the 20-character V1 LOT, the 28-character V1 label and the 14/22/30 variants. Use LotNoLayout + the stored LayoutId.
$script:LotOffsetPatterns = @(
    '(?i)\[\s*12\s*\]',
    '(?i)\.Substring\s*\(\s*12\s*,\s*1\s*\)',
    '(?i)\.Substring\s*\(\s*[01]\s*,\s*(13|14|19|20|22|28|30)\s*\)',
    '(?i)\bLength\s*(==|!=|>=|<=|>|<)\s*(13|20|28)\b',
    '(?i)SUBSTRING\s*\([^,]+,\s*13\s*,\s*1\s*\)',
    '(?i)SUBSTRING\s*\([^,]+,\s*[01]\s*,\s*(13|14|19|20|22|28|30)\s*\)',
    '(?i)\bLEFT\s*\(.*,\s*(13|20|22|28|30)\s*\)',
    '(?i)\bLEN\s*\([^)]*\)\s*(=|<>|!=|>=|<=|>|<)\s*(13|20|28)\b'
)
