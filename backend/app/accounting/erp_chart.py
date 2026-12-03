"""
ERP-style chart of accounts (6-digit codes, 202 accounts) with stable
`system_role` keys.

Why this exists
---------------
The first chart (app/accounting/chart_of_accounts.py) is a flat list of
4-digit accounts addressed by hard-coded codes (1100 cash, 1300 AR …). That
cannot express headers vs leaves, contra accounts, control accounts, or the
tax map — and hard-coded codes break the moment a user renames an account.

This module carries the full tree and, above all, the roles: business logic
must ask for a role (`VAT_OUTPUT`, `AR_CONTROL`, `DEPR_EXPENSE` …), never for
a code. Codes here are only the seeded defaults.

Rules enforced by this module
-----------------------------
  * seeding is idempotent — upsert by (company_id, code), run twice = no dupes;
  * user edits are preserved on re-seed (we only fill missing metadata);
  * no postable (leaf) account may have children; no header may carry a role
    or a subledger;
  * `system_role` is unique per company;
  * every depreciable `FA_*` has its matching `ACCDEP_*`.

The legacy 4-digit chart is NOT deleted and old journal entries are NOT
reposted: migration needs the old→new mapping reviewed first
(see `legacy_mapping()` and docs/chart_migration_mapping.md).
"""
from __future__ import annotations

from dataclasses import dataclass
from decimal import Decimal
from typing import Optional

from sqlalchemy import func
from sqlalchemy.orm import Session

from app.models.accounts import Account
from app.accounting.chart_of_accounts import ensure_account_types

# (code, name_ar, name_en, parent_code, level, account_type, normal_balance,
#  is_contra, statement, is_postable, subledger, allow_manual_posting,
#  system_role, tax_deductible)  — flags are 0/1, empty strings for "none".
_RAW_ACCOUNTS: list[tuple] = [
    # ---------------- 1 · Assets ----------------
    ("100000", "الأصول", "Assets", "", 1, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("110000", "الأصول المتداولة", "Current Assets", "100000", 2, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("111000", "النقدية بالخزينة", "Cash on Hand", "110000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("111010", "الخزينة الرئيسية", "Main Cash Box", "111000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "CASH", ""),
    ("111020", "خزينة الفرع", "Branch Cash Box", "111000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("111030", "عهد نقدية (سلفة مستديمة)", "Petty Cash Imprest", "111000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("112000", "البنوك", "Banks", "110000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("112010", "البنك - حساب جاري (جنيه)", "Bank - Current Account (EGP)", "112000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "BANK", ""),
    ("112020", "البنك - حساب جاري (عملة أجنبية)", "Bank - Current Account (FX)", "112000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("112030", "ودائع قصيرة الأجل", "Short-term Deposits", "112000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("112040", "شيكات تحت التحصيل", "Cheques Under Collection", "112000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("113000", "العملاء وأوراق القبض", "Receivables", "110000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("113010", "العملاء (حساب رقابة)", "Trade Receivables (Control)", "113000", 4, "ASSET", "D", 0, "BS", 1, "CUSTOMER", 0, "AR_CONTROL", ""),
    ("113020", "أوراق القبض (شيكات آجلة)", "Notes Receivable", "113000", 4, "ASSET", "D", 0, "BS", 1, "CUSTOMER", 0, "", ""),
    ("113030", "مخصص ديون مشكوك في تحصيلها", "Allowance for Doubtful Debts", "113000", 4, "ASSET", "C", 1, "BS", 1, "NONE", 1, "ALLOWANCE_DOUBTFUL", ""),
    ("113040", "إيرادات مستحقة (فواتير لم تصدر)", "Unbilled Receivables", "113000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("114000", "المخزون", "Inventory", "110000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("114010", "بضاعة بغرض البيع / إنتاج تام", "Merchandise / Finished Goods", "114000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "INVENTORY", ""),
    ("114020", "خامات ومواد", "Raw Materials", "114000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "INV_RAW", ""),
    ("114030", "إنتاج تحت التشغيل", "Work in Process", "114000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "INV_WIP", ""),
    ("114040", "قطع غيار ومهمات", "Spare Parts & Supplies", "114000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("114050", "بضاعة بالطريق", "Goods in Transit", "114000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("114060", "مخصص هبوط أسعار المخزون", "Inventory Write-down Allowance", "114000", 4, "ASSET", "C", 1, "BS", 1, "NONE", 1, "", ""),
    ("115000", "الضرائب والمدفوعات مقدمًا", "Tax Credits & Prepayments", "110000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("115010", "ضريبة القيمة المضافة - مشتريات (مدخلات)", "Input VAT", "115000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "VAT_INPUT", ""),
    ("115020", "ضريبة القيمة المضافة - رصيد مرحّل مدين", "VAT Credit Carried Forward", "115000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "VAT_CREDIT_FORWARD", ""),
    ("115030", "خصم وإضافة - ضريبة مخصومة من المنبع لدى الغير", "Withholding Tax Receivable (deducted by customers)", "115000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "WHT_RECEIVABLE", ""),
    ("115040", "دفعات ضريبة الدخل المقدمة", "Income Tax Prepayments", "115000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "INCOME_TAX_PREPAID", ""),
    ("115050", "مصروفات مدفوعة مقدمًا", "Prepaid Expenses", "115000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "PREPAID_EXPENSES", ""),
    ("115060", "إيجارات مدفوعة مقدمًا", "Prepaid Rent", "115000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("116000", "أرصدة مدينة أخرى", "Other Receivables", "110000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("116010", "سلف العاملين", "Employee Advances", "116000", 4, "ASSET", "D", 0, "BS", 1, "EMPLOYEE", 0, "EMPLOYEE_ADVANCES", ""),
    ("116020", "عهد العاملين", "Employee Custody", "116000", 4, "ASSET", "D", 0, "BS", 1, "EMPLOYEE", 0, "", ""),
    ("116030", "دفعات مقدمة للموردين", "Advances to Suppliers", "116000", 4, "ASSET", "D", 0, "BS", 1, "SUPPLIER", 0, "SUPPLIER_ADVANCES", ""),
    ("116040", "إيرادات مستحقة", "Accrued Income", "116000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("116050", "تأمينات لدى الغير", "Refundable Deposits", "116000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("116060", "حساب معلق (يُسوّى شهريًا)", "Suspense Account (clear monthly)", "116000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "SUSPENSE", ""),
    ("120000", "الأصول غير المتداولة", "Non-current Assets", "100000", 2, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("121000", "الأصول الثابتة (بالتكلفة)", "Fixed Assets at Cost", "120000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("121010", "أراضي", "Land", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_LAND", ""),
    ("121020", "مباني وإنشاءات", "Buildings", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_BUILDINGS", ""),
    ("121030", "آلات ومعدات", "Machinery & Equipment", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_MACHINERY", ""),
    ("121040", "وسائل نقل وانتقال", "Vehicles", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_VEHICLES", ""),
    ("121050", "أثاث ومفروشات", "Furniture & Fixtures", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_FURNITURE", ""),
    ("121060", "أجهزة حاسب آلي", "Computers & IT Equipment", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_IT", ""),
    ("121070", "عدد وأدوات", "Tools", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_TOOLS", ""),
    ("121080", "تحسينات في أماكن مستأجرة", "Leasehold Improvements", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_LEASEHOLD", ""),
    ("121090", "مشروعات تحت التنفيذ", "Capital Work in Progress", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_CWIP", ""),
    ("121100", "أصول حق الانتفاع (عقود تأجير)", "Right-of-Use Assets", "121000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "FA_ROU", ""),
    ("122000", "مجمع الإهلاك", "Accumulated Depreciation", "120000", 3, "ASSET", "C", 1, "BS", 0, "NONE", 0, "", ""),
    ("122020", "مجمع إهلاك مباني وإنشاءات", "Accumulated Depreciation - Buildings", "122000", 4, "ASSET", "C", 1, "BS", 1, "ASSET_REGISTER", 0, "ACCDEP_BUILDINGS", ""),
    ("122030", "مجمع إهلاك آلات ومعدات", "Accumulated Depreciation - Machinery & Equipment", "122000", 4, "ASSET", "C", 1, "BS", 1, "ASSET_REGISTER", 0, "ACCDEP_MACHINERY", ""),
    ("122040", "مجمع إهلاك وسائل نقل وانتقال", "Accumulated Depreciation - Vehicles", "122000", 4, "ASSET", "C", 1, "BS", 1, "ASSET_REGISTER", 0, "ACCDEP_VEHICLES", ""),
    ("122050", "مجمع إهلاك أثاث ومفروشات", "Accumulated Depreciation - Furniture & Fixtures", "122000", 4, "ASSET", "C", 1, "BS", 1, "ASSET_REGISTER", 0, "ACCDEP_FURNITURE", ""),
    ("122060", "مجمع إهلاك أجهزة حاسب آلي", "Accumulated Depreciation - Computers & IT Equipment", "122000", 4, "ASSET", "C", 1, "BS", 1, "ASSET_REGISTER", 0, "ACCDEP_IT", ""),
    ("122070", "مجمع إهلاك عدد وأدوات", "Accumulated Depreciation - Tools", "122000", 4, "ASSET", "C", 1, "BS", 1, "ASSET_REGISTER", 0, "ACCDEP_TOOLS", ""),
    ("122080", "مجمع إهلاك تحسينات في أماكن مستأجرة", "Accumulated Depreciation - Leasehold Improvements", "122000", 4, "ASSET", "C", 1, "BS", 1, "ASSET_REGISTER", 0, "ACCDEP_LEASEHOLD", ""),
    ("122100", "مجمع إهلاك أصول حق الانتفاع (عقود تأجير)", "Accumulated Depreciation - Right-of-Use Assets", "122000", 4, "ASSET", "C", 1, "BS", 1, "ASSET_REGISTER", 0, "ACCDEP_ROU", ""),
    ("123000", "الأصول غير الملموسة", "Intangible Assets", "120000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("123010", "برامج وتراخيص", "Software & Licences", "123000", 4, "ASSET", "D", 0, "BS", 1, "ASSET_REGISTER", 0, "INTANGIBLE_SOFTWARE", ""),
    ("123020", "شهرة", "Goodwill", "123000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("123030", "مجمع إطفاء الأصول غير الملموسة", "Accumulated Amortisation", "123000", 4, "ASSET", "C", 1, "BS", 1, "ASSET_REGISTER", 0, "ACCAMORT_INTANGIBLE", ""),
    ("124000", "الاستثمارات طويلة الأجل", "Long-term Investments", "120000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("124010", "استثمارات في شركات تابعة وشقيقة", "Investments in Subsidiaries & Associates", "124000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("124020", "استثمارات مالية أخرى", "Other Financial Investments", "124000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "", ""),
    ("125000", "الأصول الضريبية المؤجلة", "Deferred Tax Assets", "120000", 3, "ASSET", "D", 0, "BS", 0, "NONE", 0, "", ""),
    ("125010", "أصول ضريبية مؤجلة", "Deferred Tax Asset", "125000", 4, "ASSET", "D", 0, "BS", 1, "NONE", 1, "DEFERRED_TAX_ASSET", ""),
    # ---------------- 2 · Liabilities ----------------
    ("200000", "الخصوم", "Liabilities", "", 1, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("210000", "الخصوم المتداولة", "Current Liabilities", "200000", 2, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("211000", "الموردون وأوراق الدفع", "Payables", "210000", 3, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("211010", "الموردون (حساب رقابة)", "Trade Payables (Control)", "211000", 4, "LIABILITY", "C", 0, "BS", 1, "SUPPLIER", 0, "AP_CONTROL", ""),
    ("211020", "أوراق الدفع (شيكات آجلة)", "Notes Payable", "211000", 4, "LIABILITY", "C", 0, "BS", 1, "SUPPLIER", 0, "", ""),
    ("211030", "مستلم غير مفوتر (GR/IR)", "Goods Received Not Invoiced (GR/IR)", "211000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "GRIR_CLEARING", ""),
    ("212000", "ضريبة القيمة المضافة", "Value Added Tax", "210000", 3, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("212010", "ضريبة القيمة المضافة - مبيعات (مخرجات)", "Output VAT", "212000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "VAT_OUTPUT", ""),
    ("212020", "ضريبة القيمة المضافة - مستحقة السداد (تسوية)", "VAT Payable (settlement)", "212000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "VAT_PAYABLE", ""),
    ("212030", "ضريبة الجدول المستحقة", "Table Tax Payable", "212000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "TABLE_TAX_PAYABLE", ""),
    ("213000", "الضرائب والرسوم الأخرى المستحقة", "Other Taxes Payable", "210000", 3, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("213010", "خصم وإضافة - ضريبة مخصومة من الموردين", "Withholding Tax Payable (deducted from suppliers)", "213000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "WHT_PAYABLE", ""),
    ("213020", "ضريبة كسب العمل المستحقة", "Payroll Tax Payable", "213000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "PAYROLL_TAX_PAYABLE", ""),
    ("213030", "ضريبة الدمغة المستحقة", "Stamp Duty Payable", "213000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "STAMP_DUTY_PAYABLE", ""),
    ("213040", "ضريبة الدخل المستحقة", "Income Tax Payable", "213000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "INCOME_TAX_PAYABLE", ""),
    ("213050", "ضريبة عقارية مستحقة", "Real Estate Tax Payable", "213000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("214000", "مستحقات العاملين", "Employee Payables", "210000", 3, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("214010", "مرتبات وأجور مستحقة", "Accrued Salaries", "214000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "SALARIES_PAYABLE", ""),
    ("214020", "التأمينات الاجتماعية - حصة العامل", "Social Insurance - Employee Share", "214000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "SI_EMPLOYEE", ""),
    ("214030", "التأمينات الاجتماعية - حصة صاحب العمل", "Social Insurance - Employer Share", "214000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "SI_EMPLOYER", ""),
    ("214040", "مكافآت وحوافز مستحقة", "Accrued Bonuses", "214000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("214050", "استقطاعات أخرى من العاملين مستحقة", "Other Employee Deductions Payable", "214000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "EMPLOYEE_DEDUCTIONS_PAYABLE", ""),
    ("214060", "صندوق الشهداء وما في حكمه مستحق", "Martyrs Fund and Similar Levies Payable", "214000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "MARTYRS_FUND_PAYABLE", ""),
    ("214070", "التأمين الصحي الشامل مستحق", "Universal Health Insurance Payable", "214000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "UHI_PAYABLE", ""),
    ("215000", "مصروفات مستحقة وأرصدة دائنة أخرى", "Accruals & Other Payables", "210000", 3, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("215010", "مصروفات مستحقة", "Accrued Expenses", "215000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "ACCRUED_EXPENSES", ""),
    ("215020", "إيرادات مقدمة", "Deferred Revenue", "215000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("215030", "دفعات مقدمة من العملاء", "Customer Advances", "215000", 4, "LIABILITY", "C", 0, "BS", 1, "CUSTOMER", 0, "CUSTOMER_ADVANCES", ""),
    ("215040", "تأمينات من الغير", "Deposits Received", "215000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("215050", "دائنون متنوعون", "Sundry Creditors", "215000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("216000", "التمويل قصير الأجل", "Short-term Financing", "210000", 3, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("216010", "بنوك - سحب على المكشوف", "Bank Overdraft", "216000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("216020", "قروض قصيرة الأجل", "Short-term Loans", "216000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("216030", "الجزء المتداول من القروض طويلة الأجل", "Current Portion of Long-term Loans", "216000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("216040", "التزامات عقود التأجير - الجزء المتداول", "Lease Liabilities - Current", "216000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("217000", "المخصصات", "Provisions", "210000", 3, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("217010", "مخصص مطالبات ونزاعات", "Provision for Claims & Disputes", "217000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("217020", "مخصص ضرائب متنازع عليها", "Provision for Disputed Taxes", "217000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("217030", "مخصص ضمان", "Warranty Provision", "217000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("220000", "الخصوم طويلة الأجل", "Non-current Liabilities", "200000", 2, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("221000", "التمويل طويل الأجل", "Long-term Financing", "220000", 3, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("221010", "قروض طويلة الأجل", "Long-term Loans", "221000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("221020", "التزامات عقود التأجير - طويلة الأجل", "Lease Liabilities - Non-current", "221000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("222000", "التزامات أخرى طويلة الأجل", "Other Long-term Liabilities", "220000", 3, "LIABILITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("222010", "التزامات مزايا العاملين (نهاية الخدمة)", "Employee Benefit Obligations", "222000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("222020", "التزامات ضريبية مؤجلة", "Deferred Tax Liability", "222000", 4, "LIABILITY", "C", 0, "BS", 1, "NONE", 1, "DEFERRED_TAX_LIABILITY", ""),
    # ---------------- 3 · Equity ----------------
    ("300000", "حقوق الملكية", "Equity", "", 1, "EQUITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("310000", "رأس المال", "Share Capital", "300000", 2, "EQUITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("311010", "رأس المال المدفوع", "Paid-in Capital", "310000", 3, "EQUITY", "C", 0, "BS", 1, "NONE", 1, "OWNER_CAPITAL", ""),
    ("311020", "علاوة إصدار", "Share Premium", "310000", 3, "EQUITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("320000", "الاحتياطيات", "Reserves", "300000", 2, "EQUITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("321010", "احتياطي قانوني", "Legal Reserve", "320000", 3, "EQUITY", "C", 0, "BS", 1, "NONE", 1, "LEGAL_RESERVE", ""),
    ("321020", "احتياطيات أخرى", "Other Reserves", "320000", 3, "EQUITY", "C", 0, "BS", 1, "NONE", 1, "", ""),
    ("330000", "الأرباح المرحّلة", "Retained Earnings", "300000", 2, "EQUITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("331010", "أرباح (خسائر) مرحّلة", "Retained Earnings (Accumulated)", "330000", 3, "EQUITY", "C", 0, "BS", 1, "NONE", 1, "RETAINED_EARNINGS", ""),
    ("331020", "أرباح (خسائر) العام الحالي", "Current-Year Profit or Loss", "330000", 3, "EQUITY", "C", 0, "BS", 1, "NONE", 1, "CURRENT_YEAR_PL", ""),
    ("340000", "المسحوبات والتوزيعات", "Drawings & Distributions", "300000", 2, "EQUITY", "D", 1, "BS", 0, "NONE", 0, "", ""),
    ("341010", "مسحوبات شخصية للمالك", "Owner Drawings", "340000", 3, "EQUITY", "D", 1, "BS", 1, "NONE", 1, "OWNER_DRAWINGS", ""),
    ("341020", "توزيعات أرباح", "Dividends Declared", "340000", 3, "EQUITY", "D", 1, "BS", 1, "NONE", 1, "DIVIDENDS", ""),
    ("350000", "أرصدة افتتاحية", "Opening Balances", "300000", 2, "EQUITY", "C", 0, "BS", 0, "NONE", 0, "", ""),
    ("351010", "حساب أرصدة افتتاحية (ترحيل)", "Opening Balance Equity (migration)", "350000", 3, "EQUITY", "C", 0, "BS", 1, "NONE", 1, "OPENING_BALANCE", ""),
    # ---------------- 4 · Revenue ----------------
    ("400000", "الإيرادات", "Revenue", "", 1, "REVENUE", "C", 0, "PL", 0, "NONE", 0, "", ""),
    ("410000", "إيرادات النشاط", "Operating Revenue", "400000", 2, "REVENUE", "C", 0, "PL", 0, "NONE", 0, "", ""),
    ("411000", "المبيعات", "Sales", "410000", 3, "REVENUE", "C", 0, "PL", 0, "NONE", 0, "", ""),
    ("411010", "مبيعات محلية", "Local Sales", "411000", 4, "REVENUE", "C", 0, "PL", 1, "NONE", 1, "SALES_LOCAL", ""),
    ("411020", "مبيعات تصدير", "Export Sales", "411000", 4, "REVENUE", "C", 0, "PL", 1, "NONE", 1, "SALES_EXPORT", ""),
    ("411030", "إيرادات خدمات", "Service Revenue", "411000", 4, "REVENUE", "C", 0, "PL", 1, "NONE", 1, "SALES_SERVICES", ""),
    ("411050", "مردودات المبيعات", "Sales Returns", "411000", 4, "REVENUE", "D", 1, "PL", 1, "NONE", 1, "SALES_RETURNS", ""),
    ("411060", "خصم مسموح به", "Sales Discounts Allowed", "411000", 4, "REVENUE", "D", 1, "PL", 1, "NONE", 1, "SALES_DISCOUNT", ""),
    ("420000", "إيرادات أخرى", "Other Income", "400000", 2, "REVENUE", "C", 0, "PL", 0, "NONE", 0, "", ""),
    ("421010", "إيرادات فوائد", "Interest Income", "420000", 3, "REVENUE", "C", 0, "PL", 1, "NONE", 1, "", ""),
    ("421020", "أرباح فروق عملة", "FX Gains", "420000", 3, "REVENUE", "C", 0, "PL", 1, "NONE", 1, "FX_GAIN", ""),
    ("421030", "أرباح بيع أصول ثابتة", "Gain on Disposal of Fixed Assets", "420000", 3, "REVENUE", "C", 0, "PL", 1, "NONE", 1, "GAIN_ON_DISPOSAL", ""),
    ("421040", "إيرادات إيجارات", "Rental Income", "420000", 3, "REVENUE", "C", 0, "PL", 1, "NONE", 1, "", ""),
    ("421050", "رد مخصصات انتفى الغرض منها", "Provisions Released", "420000", 3, "REVENUE", "C", 0, "PL", 1, "NONE", 1, "", ""),
    ("421060", "إيرادات متنوعة", "Miscellaneous Income", "420000", 3, "REVENUE", "C", 0, "PL", 1, "NONE", 1, "", ""),
    # ---------------- 5 · Cost of sales ----------------
    ("500000", "تكلفة المبيعات", "Cost of Sales", "", 1, "COGS", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("510000", "تكلفة البضاعة والخدمات المباعة", "Cost of Goods & Services Sold", "500000", 2, "COGS", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("511010", "تكلفة البضاعة المباعة", "Cost of Goods Sold", "510000", 3, "COGS", "D", 0, "PL", 1, "NONE", 1, "COGS", ""),
    ("511020", "تكلفة الخدمات المقدمة", "Cost of Services", "510000", 3, "COGS", "D", 0, "PL", 1, "NONE", 1, "COST_OF_SERVICES", ""),
    ("511030", "المشتريات (نظام الجرد الدوري)", "Purchases (periodic inventory)", "510000", 3, "COGS", "D", 0, "PL", 1, "NONE", 1, "PURCHASES", ""),
    ("511040", "مردودات المشتريات", "Purchase Returns", "510000", 3, "COGS", "C", 1, "PL", 1, "NONE", 1, "PURCHASE_RETURNS", ""),
    ("511050", "خصم مكتسب", "Purchase Discounts Earned", "510000", 3, "COGS", "C", 1, "PL", 1, "NONE", 1, "PURCHASE_DISCOUNT", ""),
    ("511060", "مصروفات استيراد وجمارك", "Import Duties & Customs", "510000", 3, "COGS", "D", 0, "PL", 1, "NONE", 1, "", ""),
    ("511070", "فروق جرد وتسويات مخزون", "Inventory Count Variance & Adjustments", "510000", 3, "COGS", "D", 0, "PL", 1, "NONE", 1, "INVENTORY_ADJ", ""),
    ("520000", "تكاليف الإنتاج", "Production Costs", "500000", 2, "COGS", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("521010", "أجور مباشرة", "Direct Labour", "520000", 3, "COGS", "D", 0, "PL", 1, "NONE", 1, "", ""),
    ("521020", "مصروفات تصنيع غير مباشرة", "Manufacturing Overhead", "520000", 3, "COGS", "D", 0, "PL", 1, "NONE", 1, "", ""),
    # ---------------- 6 · Expenses ----------------
    ("600000", "المصروفات", "Expenses", "", 1, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("610000", "مصروفات البيع والتسويق", "Selling & Marketing Expenses", "600000", 2, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("611010", "دعاية وإعلان", "Advertising", "610000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("611020", "عمولات مبيعات", "Sales Commissions", "610000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("611030", "شحن وتوزيع", "Freight & Distribution", "610000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("611040", "معارض وترويج", "Exhibitions & Promotions", "610000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("620000", "المصروفات العمومية والإدارية", "General & Administrative Expenses", "600000", 2, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("621000", "مصروفات العاملين", "Personnel Expenses", "620000", 3, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("621010", "مرتبات وأجور", "Salaries & Wages", "621000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "SALARIES_EXPENSE", "Y"),
    ("621020", "مكافآت وحوافز", "Bonuses & Incentives", "621000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("621030", "التأمينات الاجتماعية - حصة صاحب العمل", "Employer Social Insurance", "621000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "SI_EXPENSE", "Y"),
    ("621040", "بدلات ومزايا", "Allowances & Benefits", "621000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("621050", "تدريب وتأهيل", "Training", "621000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("621060", "مكافأة نهاية الخدمة", "End-of-Service Benefits", "621000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "C"),
    ("621070", "التأمين الصحي الشامل - حصة صاحب العمل", "Universal Health Insurance - Employer Share", "621000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "UHI_EXPENSE", "Y"),
    ("622000", "مصروفات المقر", "Premises & Utilities", "620000", 3, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("622010", "إيجارات", "Rent", "622000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "RENT_EXPENSE", "Y"),
    ("622020", "كهرباء ومياه وغاز", "Electricity, Water & Gas", "622000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("622030", "اتصالات وإنترنت", "Telecom & Internet", "622000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("622040", "صيانة وإصلاحات", "Repairs & Maintenance", "622000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("622050", "نظافة وأمن", "Cleaning & Security", "622000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("623000", "مصروفات إدارية أخرى", "Other Administrative Expenses", "620000", 3, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("623010", "مواصلات وسفر", "Transportation & Travel", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("623020", "أتعاب مهنية واستشارات", "Professional Fees", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("623030", "قرطاسية ومطبوعات", "Stationery & Printing", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("623040", "ضيافة", "Hospitality", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "C"),
    ("623050", "اشتراكات وتراخيص", "Subscriptions & Licences", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("623060", "تأمين", "Insurance", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("623070", "رسوم حكومية ودمغات", "Government Fees & Stamps", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("623080", "ديون معدومة", "Bad Debts Expense", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "BAD_DEBT_EXPENSE", "C"),
    ("623090", "مخصص ديون مشكوك فيها (مصروف)", "Doubtful Debts Provision Expense", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "C"),
    ("623100", "ضريبة قيمة مضافة غير قابلة للخصم", "Non-recoverable VAT", "623000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "VAT_NONRECOVERABLE", "C"),
    ("624000", "الإهلاك والإطفاء", "Depreciation & Amortisation", "620000", 3, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("624010", "إهلاك الأصول الثابتة", "Depreciation Expense", "624000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "DEPR_EXPENSE", "C"),
    ("624020", "إطفاء الأصول غير الملموسة", "Amortisation Expense", "624000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "AMORT_EXPENSE", "C"),
    ("625000", "مصروفات حساسة ضريبيًا", "Tax-sensitive Expenses", "620000", 3, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("625010", "غرامات وجزاءات", "Fines & Penalties", "625000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "N"),
    ("625020", "تبرعات", "Donations", "625000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "C"),
    ("625030", "مصروفات غير مؤيدة بمستندات", "Undocumented Expenses", "625000", 4, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "UNDOCUMENTED_EXPENSE", "N"),
    ("630000", "المصروفات التمويلية", "Finance Costs", "600000", 2, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("631010", "فوائد قروض", "Loan Interest", "630000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "C"),
    ("631020", "عمولات ومصروفات بنكية", "Bank Charges", "630000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("631030", "خسائر فروق عملة", "FX Losses", "630000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "FX_LOSS", "C"),
    ("631040", "فوائد التزامات عقود التأجير", "Lease Interest", "630000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "C"),
    ("640000", "خسائر ومخصصات أخرى", "Other Losses & Provisions", "600000", 2, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("641010", "خسائر بيع أصول ثابتة", "Loss on Disposal of Fixed Assets", "640000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "LOSS_ON_DISPOSAL", "Y"),
    ("641020", "مخصصات (مصروف)", "Provisions Expense", "640000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "C"),
    ("641030", "خسائر متنوعة", "Miscellaneous Losses", "640000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "", "Y"),
    ("650000", "ضريبة الدخل", "Income Tax Expense", "600000", 2, "EXPENSE", "D", 0, "PL", 0, "NONE", 0, "", ""),
    ("651010", "ضريبة الدخل الجارية", "Current Income Tax", "650000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "INCOME_TAX_EXPENSE", "N"),
    ("651020", "ضريبة الدخل المؤجلة", "Deferred Income Tax", "650000", 3, "EXPENSE", "D", 0, "PL", 1, "NONE", 1, "DEFERRED_TAX_EXPENSE", "N"),
]


@dataclass(frozen=True)
class ErpAccount:
    code: str
    name_ar: str
    name_en: str
    parent_code: str
    level: int
    account_type: str
    normal_balance: str        # 'D' or 'C'
    is_contra: bool
    statement: str             # 'BS' | 'PL'
    is_postable: bool
    subledger: str             # NONE | CUSTOMER | SUPPLIER | EMPLOYEE | ASSET_REGISTER
    allow_manual_posting: bool
    system_role: str
    tax_deductible: str        # '' | 'Y' | 'N' | 'C'


ERP_ACCOUNTS: list[ErpAccount] = [
    ErpAccount(
        code=code, name_ar=name_ar, name_en=name_en, parent_code=parent,
        level=level, account_type=account_type, normal_balance=nb,
        is_contra=bool(contra), statement=stmt, is_postable=bool(postable),
        subledger=subledger, allow_manual_posting=bool(manual),
        system_role=role, tax_deductible=tax,
    )
    for (code, name_ar, name_en, parent, level, account_type, nb, contra,
         stmt, postable, subledger, manual, role, tax) in _RAW_ACCOUNTS
]

ROLES: set[str] = {a.system_role for a in ERP_ACCOUNTS if a.system_role}
DEPRECIABLE_ROLES = [
    "FA_BUILDINGS", "FA_MACHINERY", "FA_VEHICLES", "FA_FURNITURE",
    "FA_IT", "FA_TOOLS", "FA_LEASEHOLD", "FA_ROU",
]


# ----------------------------------------------------------------------
# Seeding
# ----------------------------------------------------------------------
def seed_erp_chart(db: Session, company_id: int) -> int:
    """Create/complete the ERP chart for one company. Returns #new accounts.

    Idempotent: matched by (company_id, code). An existing account is never
    renamed or re-typed by a later seed — only metadata that is still empty
    (parent/level/role/normal balance/statement/flags) is filled in, so user
    edits (renames, tax_deductible changes) survive every deploy.
    """
    types = ensure_account_types(db)
    existing = {
        a.code: a
        for a in db.query(Account).filter(Account.company_id == company_id).all()
    }
    created = 0
    for row in sorted(ERP_ACCOUNTS, key=lambda r: (r.level, r.code)):
        account = existing.get(row.code)
        if account is None:
            account = Account(
                company_id=company_id,
                code=row.code,
                name_ar=row.name_ar,
                name_en=row.name_en,
                account_type_id=types[row.account_type].id,
                level=row.level,
                normal_balance=row.normal_balance,
                is_contra=row.is_contra,
                statement=row.statement,
                is_postable=row.is_postable,
                subledger=row.subledger,
                allow_manual_posting=row.allow_manual_posting,
                system_role=row.system_role or None,
                tax_deductible=row.tax_deductible or None,
                is_system=bool(row.system_role),
            )
            db.add(account)
            existing[row.code] = account
            created += 1
        else:
            if account.level is None:
                account.level = row.level
            if account.normal_balance is None:
                account.normal_balance = row.normal_balance
            if account.statement is None:
                account.statement = row.statement
            if account.system_role is None and row.system_role:
                account.system_role = row.system_role
                account.is_system = True
            if account.subledger is None:
                account.subledger = row.subledger
            if account.is_postable is None:
                account.is_postable = row.is_postable
            if account.allow_manual_posting is None:
                account.allow_manual_posting = row.allow_manual_posting
    db.flush()
    by_code = {
        a.code: a
        for a in db.query(Account).filter(Account.company_id == company_id).all()
    }
    for row in ERP_ACCOUNTS:
        if not row.parent_code:
            continue
        account = by_code.get(row.code)
        parent = by_code.get(row.parent_code)
        if account is not None and parent is not None and account.parent_id != parent.id:
            account.parent_id = parent.id
    db.flush()
    return created


def account_by_role(db: Session, company_id: int, role: str) -> Account:
    """Look a ledger account up by its role — never by code (rule 1)."""
    account = (
        db.query(Account)
        .filter(Account.company_id == company_id, Account.system_role == role)
        .one_or_none()
    )
    if account is None:
        raise ValueError(
            f"System role {role} is not defined for company {company_id}. "
            f"Was seed_erp_chart() run for this company?"
        )
    return account


def code_by_role(db: Session, company_id: int, role: str) -> str:
    return account_by_role(db, company_id, role).code


def next_free_code(db: Session, company_id: int, parent_code: str) -> str:
    """Next unused 6-digit code inside a header's own block (rule 4).

    e.g. parent 623000 → 623110, 623120 … so user accounts stay under their
    header and inside the block that header owns.
    """
    parent = (
        db.query(Account)
        .filter(Account.company_id == company_id, Account.code == parent_code)
        .one_or_none()
    )
    if parent is None or parent.is_postable:
        raise ValueError(f"{parent_code} is not a header account for company {company_id}.")
    taken = {
        a.code
        for a in db.query(Account.code).filter(
            Account.company_id == company_id,
            Account.code.like(parent_code[:3] + "%"),
        ).all()
    }
    # الحسابات الفرعية تأخذ مضاعفات العشرة داخل بلوك الأب (623010, 623020 …)
    for n in range(1, 100):
        code = f"{parent_code[:3]}{n:02d}0"
        if code not in taken:
            return code
    raise ValueError(f"No free 6-digit code left under {parent_code}.")


# ----------------------------------------------------------------------
# Validation (the tests assert these return no problems)
# ----------------------------------------------------------------------
def chart_problems(db: Session, company_id: int) -> list[str]:
    problems: list[str] = []
    accounts = db.query(Account).filter(Account.company_id == company_id).all()
    by_id = {a.id: a for a in accounts}

    dup_codes = (
        db.query(Account.code, func.count(Account.id))
        .filter(Account.company_id == company_id)
        .group_by(Account.code)
        .having(func.count(Account.id) > 1)
        .all()
    )
    problems += [f"code {code} appears {n} times" for code, n in dup_codes]

    for a in accounts:
        if a.parent_id is not None and a.parent_id not in by_id:
            problems.append(f"{a.code}: parent_id {a.parent_id} missing")

    children = {}
    for a in accounts:
        if a.parent_id is not None:
            children.setdefault(a.parent_id, []).append(a)
    for a in accounts:
        if a.is_postable and children.get(a.id):
            problems.append(f"{a.code}: postable account has children")
        if not a.is_postable and (a.system_role or a.subledger not in (None, "NONE")):
            problems.append(f"{a.code}: header carries a role or subledger")

    roles: dict[str, str] = {}
    for a in accounts:
        if not a.system_role:
            continue
        if a.system_role in roles:
            problems.append(f"role {a.system_role} used by {roles[a.system_role]} and {a.code}")
        roles[a.system_role] = a.code

    for role in DEPRECIABLE_ROLES:
        accdep = role.replace("FA_", "ACCDEP_")
        if role in roles and accdep not in roles:
            problems.append(f"{role} has no {accdep}")

    for row in ERP_ACCOUNTS:
        if row.parent_code and row.parent_code not in {a.code for a in accounts}:
            problems.append(f"{row.code}: seed parent {row.parent_code} missing")
    return problems


# ----------------------------------------------------------------------
# Old (4-digit) → new (6-digit) mapping, for review before any migration
# ----------------------------------------------------------------------
# (legacy code, legacy name, new code, note)
LEGACY_MAPPING: list[tuple[str, str, str, str]] = [
    ("1000", "الأصول (رأس الشجرة)", "100000", "header only — لا يُرحَّل عليه"),
    ("1100", "الخزينة", "111010", "CASH"),
    ("1200", "البنك", "112010", "BANK"),
    ("1300", "أرصدة العملاء", "113010", "AR_CONTROL (subledger CUSTOMER)"),
    ("1350", "ضريبة القيمة المضافة المدفوعة", "115010", "VAT_INPUT"),
    ("1360", "ضريبة خصم تحت الحساب", "115030", "WHT_RECEIVABLE"),
    ("1400", "المخزون", "114010", "INVENTORY"),
    ("1500", "الأصول الثابتة", "121010…121100", "اختر حساب النوع FA_* — الشجرة الجديدة تفصل كل أصل ومجمع إهلاكه"),
    ("2000", "الخصوم (رأس الشجرة)", "200000", "header only"),
    ("2100", "أرصدة الموردين", "211010", "AP_CONTROL (subledger SUPPLIER)"),
    ("2150", "ضريبة القيمة المضافة المحصلة", "212010", "VAT_OUTPUT"),
    ("2160", "ضريبة خصم مستحقة", "213010", "WHT_PAYABLE"),
    ("2200", "قروض", "221010", "قروض طويلة الأجل (اختر 216020 للقصيرة)"),
    ("3000", "حقوق الملكية (رأس الشجرة)", "300000", "header only"),
    ("3100", "رأس مال المالك", "311010", "OWNER_CAPITAL"),
    ("3200", "مسحوبات شخصية", "341010", "OWNER_DRAWINGS"),
    ("4000", "الإيرادات (رأس الشجرة)", "400000", "header only"),
    ("4100", "المبيعات", "411010", "SALES_LOCAL"),
    ("4200", "إيرادات أخرى", "421060", "إيرادات متنوعة"),
    ("5000", "تكلفة المبيعات (رأس الشجرة)", "500000", "header only"),
    ("5100", "تكلفة البضاعة المباعة", "511010", "COGS"),
    ("6000", "المصروفات (رأس الشجرة)", "600000", "header only"),
    ("6100", "الإيجار", "622010", "RENT_EXPENSE"),
    ("6200", "الكهرباء", "622020", "كهرباء ومياه وغاز"),
    ("6300", "المرتبات", "621010", "SALARIES_EXPENSE"),
    ("6400", "المواصلات", "623010", "مواصلات وسفر"),
    ("6500", "الصيانة", "622040", "صيانة وإصلاحات"),
    ("6600", "التسويق", "611010", "دعاية وإعلان"),
    ("6900", "مصروفات أخرى", "623110", "لا يوجد مقابل مباشر — أنشئ حسابًا فرعيًا تحت 623000"),
]


def legacy_mapping_markdown(db: Optional[Session] = None, company_id: Optional[int] = None) -> str:
    """Markdown table of the old→new mapping, optionally with live line counts.

    With a session + company, each legacy account also reports how many journal
    lines reference it, so the review shows what actually carries history.
    """
    counts: dict[str, tuple[int, Decimal]] = {}
    if db is not None and company_id is not None:
        from app.models.journal import JournalEntry, JournalEntryLine

        rows = (
            db.query(
                Account.code,
                func.count(JournalEntryLine.id),
                func.coalesce(func.sum(JournalEntryLine.debit), 0),
            )
            .join(JournalEntryLine, JournalEntryLine.account_id == Account.id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(Account.company_id == company_id, JournalEntry.company_id == company_id)
            .group_by(Account.code)
            .all()
        )
        counts = {code: (int(n), Decimal(d or 0)) for code, n, d in rows}

    lines = [
        "# خريطة تحويل شجرة الحسابات القديمة → الجديدة",
        "",
        "القديمة 4 أرقام تبقى كما هي، وقيودها لا تُعاد ترحيلها. هذا الجدول للمراجعة فقط؛",
        "الترحيل الفعلي (تحويل أرصدة الافتتاح إلى الحسابات الجديدة) يتم بعد موافقتك.",
        "",
        "| الكود القديم | الاسم القديم | الكود الجديد | الدور / ملاحظة | عدد سطور القيود |",
        "| --- | --- | --- | --- | --- |",
    ]
    for code, name, new_code, note in LEGACY_MAPPING:
        n = counts.get(code, (0, Decimal("0")))[0]
        lines.append(f"| {code} | {name} | {new_code} | {note} | {n} |")
    return "\n".join(lines) + "\n"
