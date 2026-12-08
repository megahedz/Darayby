import 'package:flutter/material.dart';
import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import 'bank_model.dart';

/// البنوك — تعريف الحسابات البنكية التي تتعامل معها الشركة، بنفس نمط
/// تعريف العملاء والموردين: زر إضافة، بحث، ثم بطاقة لكل بنك.
/// الرصيد المحاسبي يبقى على حساب «البنك» (1200) ويُعرض في شاشة الخزنة والبنك.
class BanksScreen extends StatefulWidget {
  const BanksScreen({super.key});

  @override
  State<BanksScreen> createState() => _BanksScreenState();
}

class _BanksScreenState extends State<BanksScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  late Future<List<BankAccountSummary>> _future;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    setState(() {
      _future = _api.getBankAccounts(AppConfig.companyId).then((list) =>
          list.map((e) => BankAccountSummary.fromJson(e as Map<String, dynamic>)).toList());
    });
  }

  Future<void> _openAddBankSheet() async {
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => const _AddBankSheet(),
    );
    if (created == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: const AppHeader(title: 'البنوك', showBack: true),
      body: FutureBuilder<List<BankAccountSummary>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('تعذر تحميل قائمة البنوك.',
                      style: TextStyle(color: AppColors.textSecondary)),
                  const SizedBox(height: 10),
                  GradientButton(onPressed: _load, child: const Text('إعادة المحاولة')),
                ],
              ),
            );
          }
          final all = snapshot.data!;
          final banks = all.where((b) {
            if (_query.isEmpty) return true;
            return b.name.contains(_query) ||
                (b.accountNumber ?? '').contains(_query) ||
                (b.iban ?? '').contains(_query);
          }).toList();
          return Column(
            children: [
              Padding(
                padding: PageContainer.paddingOf(context, top: 12, bottom: 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GradientButton.icon(
                      onPressed: _openAddBankSheet,
                      icon: const Icon(Icons.add_rounded, size: 20),
                      label: const Text('إضافة بنك'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      onChanged: (v) => setState(() => _query = v),
                      decoration: const InputDecoration(
                        hintText: 'البحث باسم البنك أو رقم الحساب...',
                        prefixIcon: Icon(Icons.search_rounded, color: AppColors.textSecondary),
                        contentPadding: EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () async => _load(),
                  color: AppColors.primary,
                  child: banks.isEmpty
                      ? ListView(
                          padding: const EdgeInsets.all(24),
                          children: const [
                            SizedBox(height: 40),
                            Icon(Icons.account_balance_rounded,
                                size: 44, color: AppColors.borderStrong),
                            SizedBox(height: 12),
                            Text(
                              'لا توجد بنوك معرَّفة بعد.\nاضغط «إضافة بنك» لتسجيل أول حساب بنكي.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: AppColors.textSecondary, height: 1.6),
                            ),
                          ],
                        )
                      : ListView.separated(
                          padding: PageContainer.paddingOf(context, top: 14, bottom: 24),
                          itemCount: banks.length + 1,
                          separatorBuilder: (_, __) => const SizedBox(height: 10),
                          itemBuilder: (context, i) {
                            if (i == banks.length) return const _BankBalanceHint();
                            final b = banks[i];
                            return SectionCard(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              child: AppListTile(
                                icon: Icons.account_balance_rounded,
                                iconColor: AppColors.primary,
                                iconBackground: AppColors.blueTint,
                                title: b.name,
                                subtitle: b.detailLine,
                                onTap: () => showModalBottomSheet<void>(
                                  context: context,
                                  isScrollControlled: true,
                                  shape: const RoundedRectangleBorder(
                                      borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
                                  builder: (_) => _BankDetailsSheet(bank: b),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _BankBalanceHint extends StatelessWidget {
  const _BankBalanceHint();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: const [
          Icon(Icons.info_outline_rounded, size: 15, color: AppColors.textSecondary),
          SizedBox(width: 6),
          Expanded(
            child: Text(
              'الرصيد المحاسبي للبنك يظهر في شاشة «الخزنة والبنك».',
              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

class _BankDetailsSheet extends StatelessWidget {
  const _BankDetailsSheet({required this.bank});
  final BankAccountSummary bank;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconTile(
                icon: Icons.account_balance_rounded,
                background: AppColors.blueTint,
                color: AppColors.primary,
                size: 46,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(bank.name,
                    style: const TextStyle(
                        fontSize: 19, fontWeight: FontWeight.w800, color: AppColors.navy)),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _DetailRow(label: 'رقم الحساب', value: bank.accountNumber),
          _DetailRow(label: 'الآيبان (IBAN)', value: bank.iban),
          _DetailRow(label: 'الفرع', value: bank.branch),
          _DetailRow(label: 'ملاحظات', value: bank.notes),
          const SizedBox(height: 18),
          GradientButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('تم'),
          ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});
  final String label;
  final String? value;

  @override
  Widget build(BuildContext context) {
    final text = (value == null || value!.trim().isEmpty) ? '—' : value!;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 108,
            child: Text(label,
                style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
          ),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w700, color: AppColors.navy)),
          ),
        ],
      ),
    );
  }
}

class _AddBankSheet extends StatefulWidget {
  const _AddBankSheet();

  @override
  State<_AddBankSheet> createState() => _AddBankSheetState();
}

class _AddBankSheetState extends State<_AddBankSheet> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _nameController = TextEditingController();
  final _accountController = TextEditingController();
  final _ibanController = TextEditingController();
  final _branchController = TextEditingController();
  final _notesController = TextEditingController();
  bool _saving = false;

  Future<void> _save() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('من فضلك أدخل اسم البنك')));
      return;
    }
    setState(() => _saving = true);
    try {
      final res = await _api.createBankAccount(
        companyId: AppConfig.companyId,
        name: name,
        accountNumber: _accountController.text.trim(),
        iban: _ibanController.text.trim(),
        branch: _branchController.text.trim(),
        notes: _notesController.text.trim(),
      );
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop(true);
      if (res['queued'] == true) {
        messenger.showSnackBar(const SnackBar(
            content: Text('تم حفظ البنك على الجهاز — سيُرفع تلقائيًا عند عودة الاتصال')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر حفظ البنك. حاول مرة أخرى.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('بنك جديد',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.navy)),
            const SizedBox(height: 16),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'اسم البنك',
                prefixIcon: Icon(Icons.account_balance_rounded, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _accountController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'رقم الحساب (اختياري)',
                prefixIcon: Icon(Icons.numbers_rounded, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _ibanController,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: 'الآيبان IBAN (اختياري)',
                prefixIcon: Icon(Icons.credit_card_rounded, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _branchController,
              decoration: const InputDecoration(
                labelText: 'الفرع (اختياري)',
                prefixIcon: Icon(Icons.store_mall_directory_outlined, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _notesController,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'ملاحظات', alignLabelWithHint: true),
            ),
            const SizedBox(height: 20),
            GradientButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }
}
