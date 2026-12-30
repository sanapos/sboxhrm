import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../utils/app_error_utils.dart';
import '../utils/paged_load_utils.dart';
import '../widgets/app_button.dart';
import '../widgets/app_responsive_dialog.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/hrm_fab_clearance.dart';
import 'system_admin/admin_dialog_submit.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/sbox/scroll_aware_fab.dart';
class HrDocumentsScreen extends StatefulWidget {
  final String? highlightId;
  const HrDocumentsScreen({super.key, this.highlightId});

  @override
  State<HrDocumentsScreen> createState() => _HrDocumentsScreenState();
}

class _HrDocumentsScreenState extends State<HrDocumentsScreen>
    with SingleTickerProviderStateMixin {
  final ApiService _apiService = ApiService();
  late TabController _tabController;
  bool _isLoading = false;
  List<Map<String, dynamic>> _documents = [];
  List<Map<String, dynamic>> _expiringDocs = [];
  int _currentPage = 1;
  final int _pageSize = 20;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) setState(() => _currentPage = 1);
    });
    _loadData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final docs = await fetchAllPagedMaps(
        (p, s) => _apiService.getHrDocuments(page: p, pageSize: s),
        pageSize: 500,
      );
      final expiringRes = await _apiService.getExpiringDocuments();
      setState(() {
        _documents = docs;
        if (expiringRes['isSuccess'] == true) {
          _expiringDocs =
              List<Map<String, dynamic>>.from(expiringRes['data'] ?? []);
        }
      });
    } catch (e) {
      debugPrint('Error loading HR documents: $e');
    }
    setState(() => _isLoading = false);
    _maybeOpenHighlight();
  }

  bool _highlightOpened = false;
  void _maybeOpenHighlight() {
    if (_highlightOpened) return;
    final id = widget.highlightId;
    if (id == null || id.isEmpty) return;
    Map<String, dynamic>? match;
    for (final d in _expiringDocs) {
      if (d['id']?.toString() == id) {
        match = d;
        break;
      }
    }
    if (match == null) {
      for (final d in _documents) {
        if (d['id']?.toString() == id) {
          match = d;
          break;
        }
      }
    }
    if (match == null) return;
    _highlightOpened = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _showDocumentDialog(doc: match);
    });
  }

  Color _getDocTypeColor(String? type) {
    switch (type?.toLowerCase()) {
      case 'contract':
        return HrmPageChrome.primaryNavy;
      case 'certificate':
        return HrmPageChrome.primaryNavy;
      case 'id_card':
        return const Color(0xFFEA580C);
      case 'insurance':
        return SboxColors.success;
      case 'license':
        return HrmPageChrome.primaryNavy;
      default:
        return SboxColors.slate500;
    }
  }

  String _getDocTypeLabel(String? type) {
    switch (type?.toLowerCase()) {
      case 'contract':
        return 'Hợp đồng';
      case 'certificate':
        return 'Bằng cấp';
      case 'id_card':
        return 'CMND/CCCD';
      case 'insurance':
        return 'Bảo hiểm';
      case 'license':
        return 'Giấy phép';
      default:
        return type ?? 'Khác';
    }
  }

  IconData _getDocTypeIcon(String? type) {
    switch (type?.toLowerCase()) {
      case 'contract':
        return Icons.description;
      case 'certificate':
        return Icons.workspace_premium;
      case 'id_card':
        return Icons.badge;
      case 'insurance':
        return Icons.health_and_safety;
      case 'license':
        return Icons.card_membership;
      default:
        return Icons.insert_drive_file;
    }
  }

  @override
  Widget build(BuildContext context) {
    final canCreateDoc =
        Provider.of<PermissionProvider>(context, listen: false)
            .canCreate('HrDocument');
    return Scaffold(
      backgroundColor: const Color(0xFFF0F4F8),
      body: Column(
        children: [
          _buildTabBar(),
          Expanded(
            child: HrmFabClearance(
              fabVisible: canCreateDoc,
              extendedFab: true,
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : TabBarView(controller: _tabController, children: [
                      _buildDocumentsList(_documents),
                      _buildExpiringList(),
                    ]),
            ),
          ),
        ],
      ),
      floatingActionButton:
          Provider.of<PermissionProvider>(context, listen: false)
                  .canCreate('HrDocument')
              ? SboxFabExtended(
                  onPressed: () => _showDocumentDialog(),
                  icon: const Icon(Icons.note_add),
                  label: Text(tr('Thêm tài liệu')),
                  backgroundColor: SboxColors.isBoss ? SboxColors.action : HrmPageChrome.primaryNavy,
                )
              : null,
    );
  }

  Widget _buildTabBar() {
    return Material(
      color: Colors.white,
      child: TabBar(
        controller: _tabController,
        indicatorColor: HrmPageChrome.primaryNavy,
        indicatorWeight: 3,
        labelColor: HrmPageChrome.primaryNavy,
        unselectedLabelColor: SboxColors.slate600,
        tabs: [
          Tab(text: tr('Tất cả (${_documents.length})')),
          Tab(text: tr('Sắp hết hạn (${_expiringDocs.length})')),
        ],
      ),
    );
  }

  Widget _buildDocumentsList(List<Map<String, dynamic>> docs) {
    if (docs.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.folder_open, size: 80, color: SboxColors.slate300),
          const SizedBox(height: 16),
          Text(tr('Chưa có tài liệu'),
              style: TextStyle(color: SboxColors.slate500, fontSize: 16)),
        ]),
      );
    }
    final totalCount = docs.length;
    final totalPages = (totalCount / _pageSize).ceil().clamp(1, 99999);
    final page = _currentPage.clamp(1, totalPages);
    final startIndex = (page - 1) * _pageSize;
    final endIndex = (page * _pageSize).clamp(0, totalCount);
    final paginatedDocs =
        docs.sublist(startIndex.clamp(0, totalCount), endIndex);

    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            itemCount: paginatedDocs.length,
            itemBuilder: (ctx, i) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: SboxColors.slate200),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: _buildDocDeckItem(paginatedDocs[i]),
              ),
            ),
          ),
        ),
        if (totalPages > 1)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: SboxColors.slate200)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(tr('Hiển thị ${startIndex + 1}-$endIndex / $totalCount'),
                  style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                ),
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left, size: 20),
                      onPressed: page > 1
                          ? () => setState(() => _currentPage = page - 1)
                          : null,
                      visualDensity: VisualDensity.compact,
                    ),
                    Text(tr('$page / $totalPages'),
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w500)),
                    IconButton(
                      icon: const Icon(Icons.chevron_right, size: 20),
                      onPressed: page < totalPages
                          ? () => setState(() => _currentPage = page + 1)
                          : null,
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildExpiringList() {
    if (_expiringDocs.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.verified, size: 80, color: SboxColors.okSwatch[200]),
          const SizedBox(height: 16),
          Text(tr('Không có tài liệu sắp hết hạn'),
              style: TextStyle(color: SboxColors.slate500, fontSize: 16)),
        ]),
      );
    }
    final totalCount = _expiringDocs.length;
    final totalPages = (totalCount / _pageSize).ceil().clamp(1, 99999);
    final page = _currentPage.clamp(1, totalPages);
    final startIndex = (page - 1) * _pageSize;
    final endIndex = (page * _pageSize).clamp(0, totalCount);
    final paginatedDocs =
        _expiringDocs.sublist(startIndex.clamp(0, totalCount), endIndex);

    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            itemCount: paginatedDocs.length,
            itemBuilder: (ctx, i) {
              final doc = paginatedDocs[i];
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: SboxColors.slate200),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.05),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: _buildDocDeckItem(doc, showWarning: true),
                ),
              );
            },
          ),
        ),
        if (totalPages > 1)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: SboxColors.slate200)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(tr('Hiển thị ${startIndex + 1}-$endIndex / $totalCount'),
                  style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                ),
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left, size: 20),
                      onPressed: page > 1
                          ? () => setState(() => _currentPage = page - 1)
                          : null,
                      visualDensity: VisualDensity.compact,
                    ),
                    Text(tr('$page / $totalPages'),
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w500)),
                    IconButton(
                      icon: const Icon(Icons.chevron_right, size: 20),
                      onPressed: page < totalPages
                          ? () => setState(() => _currentPage = page + 1)
                          : null,
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildDocDeckItem(Map<String, dynamic> doc,
      {bool showWarning = false}) {
    final type = doc['documentType'] ?? doc['type'];
    final color = _getDocTypeColor(type);
    final expDate = doc['expiryDate'] ?? doc['expirationDate'];
    return InkWell(
      onTap: () => _showDocumentDialog(doc: doc),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                  color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10)),
              child: Icon(_getDocTypeIcon(type), color: SboxColors.isBoss ? SboxColors.iconOnBox : color, size: 18),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      trLabel(doc['title'] ??
                          doc['name'] ??
                          doc['documentName'] ??
                          'Tài liệu'),
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 14),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(
                    tr([
                      _getDocTypeLabel(type),
                      if (doc['employeeName'] != null) doc['employeeName'],
                      if (expDate != null) 'Hết hạn: ${_formatDate(expDate)}',
                    ].join(' · ')),
                    style: TextStyle(
                        fontSize: 12,
                        color: showWarning
                            ? SboxColors.warning
                            : SboxColors.slate500),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (showWarning)
              const Icon(Icons.warning_amber,
                  size: 16, color: SboxColors.warning),
            if (Provider.of<PermissionProvider>(context, listen: false)
                    .canEdit('HrDocument') ||
                Provider.of<PermissionProvider>(context, listen: false)
                    .canDelete('HrDocument'))
              PopupMenuButton<String>(
                icon: Icon(Icons.more_vert, color: SboxColors.slate400, size: 18),
                itemBuilder: (_) => [
                  if (Provider.of<PermissionProvider>(context, listen: false)
                      .canEdit('HrDocument'))
                    PopupMenuItem(
                        value: 'edit',
                        child: Row(children: [
                          Icon(Icons.edit, size: 16),
                          SizedBox(width: 8),
                          Text(tr('Sửa'))
                        ])),
                  if (Provider.of<PermissionProvider>(context, listen: false)
                      .canDelete('HrDocument'))
                    PopupMenuItem(
                        value: 'delete',
                        child: Row(children: [
                          Icon(Icons.delete, size: 16, color: Colors.red),
                          SizedBox(width: 8),
                          Text(tr('Xóa'), style: TextStyle(color: Colors.red))
                        ])),
                ],
                onSelected: (v) {
                  final perm =
                      Provider.of<PermissionProvider>(context, listen: false);
                  if (v == 'edit' && perm.canEdit('HrDocument')) {
                    _showDocumentDialog(doc: doc);
                  }
                  if (v == 'delete' && perm.canDelete('HrDocument')) {
                    _deleteDocument(doc);
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  String _formatDate(dynamic date) {
    if (date == null) return '';
    try {
      final d = DateTime.parse(date.toString());
      return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
    } catch (_) {
      return date.toString();
    }
  }

  Future<void> _deleteDocument(Map<String, dynamic> doc) async {
    final confirm = await AppResponsiveDialog.confirmDelete(
      context: context,
      itemName: doc['title'] ?? doc['name'] ?? 'tài liệu',
    );
    if (confirm != true) return;
    try {
      final res = await _apiService.deleteHrDocument(doc['id']?.toString() ?? '');
      if (res['isSuccess'] != true) {
        appNotification.showError(
            title: 'Không xóa được tài liệu',
            message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      }
      _loadData();
    } catch (e) {
      debugPrint('Error deleting document: $e');
    }
  }

  void _showDocumentDialog({Map<String, dynamic>? doc}) {
    final isEdit = doc != null;
    final nameCtrl = TextEditingController(
        text: doc?['title'] ?? doc?['name'] ?? doc?['documentName'] ?? '');
    final typeCtrl =
        TextEditingController(text: doc?['documentType'] ?? doc?['type'] ?? '');
    final numberCtrl = TextEditingController(
        text: doc?['documentNumber'] ?? doc?['number'] ?? '');
    final noteCtrl =
        TextEditingController(text: doc?['notes'] ?? doc?['description'] ?? '');

    AppResponsiveDialog.show(
      context: context,
      title: isEdit ? 'Sửa tài liệu' : 'Thêm tài liệu',
      icon: isEdit ? Icons.edit : Icons.note_add,
      maxWidth: 420,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
            controller: nameCtrl,
            decoration: InputDecoration(
                labelText: tr('Tên tài liệu *'),
                prefixIcon: const Icon(Icons.description, size: 20),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10)))),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: typeCtrl.text.isNotEmpty ? typeCtrl.text : null,
          decoration: InputDecoration(
              labelText: tr('Loại'),
              prefixIcon: const Icon(Icons.category, size: 20),
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
          items: [
            DropdownMenuItem(value: 'contract', child: Text(tr('Hợp đồng'))),
            DropdownMenuItem(value: 'certificate', child: Text(tr('Bằng cấp'))),
            DropdownMenuItem(value: 'id_card', child: Text(tr('CMND/CCCD'))),
            DropdownMenuItem(value: 'insurance', child: Text(tr('Bảo hiểm'))),
            DropdownMenuItem(value: 'license', child: Text(tr('Giấy phép'))),
          ],
          onChanged: (v) => typeCtrl.text = v ?? '',
        ),
        const SizedBox(height: 12),
        TextField(
            controller: numberCtrl,
            decoration: InputDecoration(
                labelText: tr('Số tài liệu'),
                prefixIcon: const Icon(Icons.tag, size: 20),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10)))),
        const SizedBox(height: 12),
        TextField(
          controller: noteCtrl,
          maxLines: 3,
          decoration: InputDecoration(
              labelText: tr('Ghi chú'),
              prefixIcon: const Icon(Icons.notes, size: 20),
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
        ),
      ]),
      actions: AppDialogActions(
        onCancel: () => Navigator.pop(context),
        onConfirm: () async {
          if (nameCtrl.text.trim().isEmpty) {
            appNotification.showWarning(
                title: 'Chưa nhập tên tài liệu',
                message: 'Nhập tên rồi lưu lại.');
            return;
          }
          final data = {
            'title': nameCtrl.text,
            'documentName': nameCtrl.text,
            'name': nameCtrl.text,
            'documentType': typeCtrl.text,
            'type': typeCtrl.text,
            'documentNumber': numberCtrl.text,
            'number': numberCtrl.text,
            'notes': noteCtrl.text,
            'description': noteCtrl.text,
          };
          final navigator = Navigator.of(context);
          try {
            final res = isEdit
                ? await _apiService.updateHrDocument(
                    doc['id']?.toString() ?? '', data)
                : await _apiService.createHrDocument(data);
            // Máy chủ từ chối thì giữ bảng để không mất phần đã nhập.
            if (res['isSuccess'] != true) {
              appNotification.showError(
                  title: 'Không lưu được tài liệu',
                  message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
              return;
            }
            navigator.pop();
            _loadData();
          } catch (e) {
            if (context.mounted) {
              appNotification.showError(
                  title: 'Không lưu được tài liệu', message: AppErrorUtils.userMessage(e));
            }
          }
        },
        confirmLabel: isEdit ? 'Cập nhật' : 'Tạo',
        confirmIcon: isEdit ? Icons.save : Icons.add,
      ),
    ).then((_) => AdminDialogSubmit.disposeLater([nameCtrl, typeCtrl, numberCtrl, noteCtrl]));
  }
}
