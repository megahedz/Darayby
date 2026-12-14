# قوالب مصلحة الضرائب الرسمية (report_templates)

الملفات هنا هي قوالب المصلحة الأصلية كما نُزّلت من مواقعها الرسمية، بلا أي
تعديل. `tax_exports.template_headers()` بيقرأ منها صف العناوين (صف 1) وصف
أكواد الحقول (صف 2)، فتصدير CSV/Excel بيطلع مطابق للقالب عمود بعمود.

| الملف | القالب الرسمي | المصدر |
| --- | --- | --- |
| `vat_sales_template.xlsx` | `Sales_Template.xlsx` — مستندات المبيعات (ورقة `Sales Invoices`) | https://portal.eta.gov.eg/sites/default/files/2022-07/Sales_Template.xlsx (صفحة «Value Added Tax forms») |
| `vat_purchases_template.xlsx` | `Purchase_Template.xlsx` — مستندات المشتريات (ورقة `Purchase Invoices`) | https://portal.eta.gov.eg/sites/default/files/2022-07/Purchase_Template.xlsx |
| `form41_wht_template.xlsx` | نموذج 41 — خصم وإضافة (ورقة `Sheet1`) | https://eta.gov.eg/sites/default/files/2021-01/نموذج%2041_0.xlsx (صفحة «نماذج اقرارات الخصم والتحصيل») |

تاريخ التنزيل: 13 ديسمبر 2026.

ملاحظة: قالب المرتبات (`payroll_private_sector_template.xlsx`) لسه مش موجود في
المستودع، فتصدير المرتبات بياخد أكواد الحقول من جدول `PAYROLL_EXPORT_CODES`
في `tax_returns.py` — لو نُزّل القالب يومًا، بياخد الأولوية تلقائيًا.
