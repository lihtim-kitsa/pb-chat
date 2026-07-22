import 'package:flutter/material.dart';
import 'package:app/src/rust/api/backup.dart';

class SettingsScreen extends StatefulWidget {
  final String dbPath;
  const SettingsScreen({super.key, required this.dbPath});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _pathController = TextEditingController();
  String _status = '';

  Future<void> _exportBackup() async {
    final pwd = _passwordController.text;
    final path = _pathController.text;
    if (pwd.isEmpty || path.isEmpty) {
      setState(() => _status = 'Please provide password and path.');
      return;
    }
    setState(() => _status = 'Exporting...');
    try {
      await exportEncryptedBackup(
        password: pwd,
        dbPath: widget.dbPath,
        outPath: path,
      );
      setState(() => _status = 'Export successful!');
    } catch (e) {
      setState(() => _status = 'Export failed: $e');
    }
  }

  Future<void> _importBackup() async {
    final pwd = _passwordController.text;
    final path = _pathController.text;
    if (pwd.isEmpty || path.isEmpty) {
      setState(() => _status = 'Please provide password and path.');
      return;
    }
    setState(() => _status = 'Importing...');
    try {
      await importEncryptedBackup(
        password: pwd,
        backupPath: path,
        dbPath: widget.dbPath,
      );
      setState(() => _status = 'Import successful! Please restart app.');
    } catch (e) {
      setState(() => _status = 'Import failed: $e');
    }
  }

  @override
  void dispose() {
    _passwordController.dispose();
    _pathController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Encrypted Local Backups', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            TextField(
              controller: _passwordController,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Encryption Password', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _pathController,
              decoration: const InputDecoration(labelText: 'Backup File Path', border: OutlineInputBorder(), hintText: 'e.g., C:\\backup.enc'),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                ElevatedButton(onPressed: _exportBackup, child: const Text('Export Backup')),
                const SizedBox(width: 16),
                ElevatedButton(onPressed: _importBackup, child: const Text('Import Backup')),
              ],
            ),
            const SizedBox(height: 24),
            Text(_status, style: TextStyle(color: _status.contains('failed') ? Colors.red : Colors.green)),
          ],
        ),
      ),
    );
  }
}
