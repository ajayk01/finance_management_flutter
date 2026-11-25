import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/direct_sql_service.dart';

class MCCLocationScreen extends StatefulWidget {
  const MCCLocationScreen({super.key});

  @override
  State<MCCLocationScreen> createState() => _MCCLocationScreenState();
}

class _MCCLocationScreenState extends State<MCCLocationScreen> {
  static const _primary = Color(0xFF2563EB);
  static const _success = Color(0xFF22C55E);
  static const _danger = Color(0xFFEF4444);

  bool _loading = true;
  List<Map<String, dynamic>> _locations = [];
  List<Map<String, dynamic>> _mccCodes = [];
  String _search = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        DirectSqlService.getAllMCCLocations(),
        DirectSqlService.getAllMCCCodes(),
      ]);
      if (!mounted) return;
      setState(() {
        _locations = results[0];
        _mccCodes = results[1];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _toast('Error loading MCC locations: $e', _danger);
    }
  }

  void _toast(String message, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: color),
    );
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _search.trim().toLowerCase();
    if (q.isEmpty) return _locations;
    return _locations.where((l) {
      return '${l['name']} ${l['mcc_code']} ${l['mcc_name']}'
          .toLowerCase()
          .contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('MCC Locations'), elevation: 0),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
                children: [
                  TextField(
                    decoration: InputDecoration(
                      hintText: 'Search locations',
                      prefixIcon: const Icon(Icons.search),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onChanged: (v) => setState(() => _search = v),
                  ),
                  const SizedBox(height: 16),
                  _buildList(),
                ],
              ),
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showForm(),
        backgroundColor: _primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Add'),
      ),
    );
  }

  Widget _buildList() {
    final items = _filtered;
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Center(
          child: Text(
            _locations.isEmpty
                ? 'No MCC locations added yet'
                : 'No locations match "$_search"',
            style: TextStyle(fontSize: 16, color: Colors.grey[600]),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'MCC Locations (${items.length})',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 12),
        for (final location in items) _buildItem(location),
      ],
    );
  }

  Widget _buildItem(Map<String, dynamic> location) {
    final name = location['name']?.toString() ?? '';
    final mccCode = location['mcc_code']?.toString() ?? '-';
    final mccName = location['mcc_name']?.toString() ?? '';
    final link = location['gmap_link']?.toString() ?? '';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey[200]!),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  mccName.isEmpty ? 'MCC $mccCode' : 'MCC $mccCode - $mccName',
                  style: TextStyle(fontSize: 13, color: Colors.grey[600]),
                ),
                if (link.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    link,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: _primary),
                  ),
                ],
              ],
            ),
          ),
          if (link.isNotEmpty)
            IconButton(
              tooltip: 'Copy map link',
              icon: const Icon(Icons.copy, size: 20, color: Colors.grey),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (mounted) _toast('Map link copied', _success);
              },
            ),
          IconButton(
            icon: const Icon(Icons.edit_outlined, color: _primary),
            onPressed: () => _showForm(location),
          ),
          IconButton(
            icon: const Icon(Icons.delete, color: _danger),
            onPressed: () => _confirmDelete(location),
          ),
        ],
      ),
    );
  }

  void _showForm([Map<String, dynamic>? location]) {
    if (_mccCodes.isEmpty) {
      _toast('Add an MCC code first', _danger);
      return;
    }

    final isEdit = location != null;
    final id = isEdit ? int.tryParse(location['id']?.toString() ?? '') : null;
    if (isEdit && id == null) {
      _toast('Unable to edit this location. Invalid ID.', _danger);
      return;
    }

    final formKey = GlobalKey<FormState>();
    final nameController =
        TextEditingController(text: location?['name']?.toString() ?? '');
    final linkController =
        TextEditingController(text: location?['gmap_link']?.toString() ?? '');
    String? selectedMccId = location?['mcc_id']?.toString();
    if (selectedMccId != null &&
        !_mccCodes.any((c) => c['id'].toString() == selectedMccId)) {
      selectedMccId = null;
    }

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(isEdit ? 'Edit MCC Location' : 'Add MCC Location'),
        content: Form(
          key: formKey,
          child: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: selectedMccId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'MCC Code',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    items: [
                      for (final code in _mccCodes)
                        DropdownMenuItem(
                          value: code['id'].toString(),
                          child: Text(
                            '${code['mcc_code']} - ${code['name']}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => selectedMccId = v,
                    validator: (v) =>
                        v == null || v.isEmpty ? 'MCC code is required' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: nameController,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(
                      labelText: 'Name',
                      hintText: 'e.g., Reliance Fresh, Anna Nagar',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? 'Name is required'
                        : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: linkController,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      labelText: 'Google Maps Link (Optional)',
                      hintText: 'https://maps.app.goo.gl/...',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: _primary),
            onPressed: () async {
              if (!formKey.currentState!.validate()) return;
              Navigator.pop(dialogContext);
              await _save(
                id: id,
                mccId: int.parse(selectedMccId!),
                name: nameController.text,
                gmapLink: linkController.text,
              );
            },
            child: Text(
              isEdit ? 'Update' : 'Add',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _save({
    required int? id,
    required int mccId,
    required String name,
    required String gmapLink,
  }) async {
    try {
      if (id != null) {
        await DirectSqlService.updateMCCLocation(
          id: id,
          mccId: mccId,
          name: name,
          gmapLink: gmapLink,
        );
      } else {
        await DirectSqlService.createMCCLocation(
          mccId: mccId,
          name: name,
          gmapLink: gmapLink,
        );
      }
      if (!mounted) return;
      _toast(
        id != null ? 'MCC location updated' : 'MCC location added',
        _success,
      );
      _load();
    } catch (e) {
      if (mounted) _toast('Error: $e', _danger);
    }
  }

  void _confirmDelete(Map<String, dynamic> location) {
    final id = int.tryParse(location['id']?.toString() ?? '') ?? 0;
    if (id <= 0) {
      _toast('Unable to delete this location. Invalid ID.', _danger);
      return;
    }

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete MCC Location'),
        content: Text(
          'Delete "${location['name']}"? Transactions linked to it will '
          'keep their MCC code but lose the location.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              try {
                await DirectSqlService.deleteMCCLocation(id);
                if (!mounted) return;
                _toast('MCC location deleted', _success);
                _load();
              } catch (e) {
                if (mounted) _toast('Error deleting location: $e', _danger);
              }
            },
            child: const Text('Delete', style: TextStyle(color: _danger)),
          ),
        ],
      ),
    );
  }
}
