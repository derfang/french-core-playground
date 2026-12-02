import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import '../services/progress_service.dart';
import '../services/sync_service.dart';

class SyncStatusScreen extends StatefulWidget {
  const SyncStatusScreen({super.key});

  @override
  State<SyncStatusScreen> createState() => _SyncStatusScreenState();
}

class _SyncStatusScreenState extends State<SyncStatusScreen> {
  final SyncService _sync = SyncService();
  final ProgressService _progress = ProgressService();

  @override
  void initState() {
    super.initState();
    _sync.isSyncing.addListener(_onUpdate);
    _sync.lastSynced.addListener(_onUpdate);
    _sync.lastError.addListener(_onUpdate);
    _sync.syncStatus.addListener(_onUpdate);
    _progress.pendingSyncCountNotifier.addListener(_onUpdate);
  }

  @override
  void dispose() {
    _sync.isSyncing.removeListener(_onUpdate);
    _sync.lastSynced.removeListener(_onUpdate);
    _sync.lastError.removeListener(_onUpdate);
    _sync.syncStatus.removeListener(_onUpdate);
    _progress.pendingSyncCountNotifier.removeListener(_onUpdate);
    super.dispose();
  }

  void _onUpdate() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final user =
        Firebase.apps.isNotEmpty ? FirebaseAuth.instance.currentUser : null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Diagnostics Sync Cloud'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Synchroniser depuis le cloud',
            onPressed: _sync.isSyncing.value ? null : _sync.forceSyncDown,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.account_circle),
              title: Text(user?.email ?? (user?.isAnonymous == true ? 'Session anonyme' : 'Hors ligne')),
              subtitle: Text('UID: ${user?.uid ?? "N/A"}'),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _stat('Maîtrisés', '${_progress.knownWordIds.length}', Colors.greenAccent),
                  _stat('En cours', '${_progress.allProgress.length}', Colors.blueAccent),
                  _stat('À apprendre', '${_progress.queuedWordsToLearn.length}', Colors.amberAccent),
                  _stat('En attente', '${_progress.pendingSyncWordIds.length}', Colors.orangeAccent),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _sync.isSyncing.value ? null : _sync.forceSyncDown,
                  icon: const Icon(Icons.cloud_download_outlined),
                  label: const Text('Tirer (Cloud → Local)'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _sync.isSyncing.value ? null : _sync.forceSyncUp,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('Envoyer (Local → Cloud)'),
                ),
              ),
            ],
          ),
          if (_sync.lastError.value != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'Dernière erreur : ${_sync.lastError.value}',
                style: const TextStyle(color: Colors.redAccent),
              ),
            ),
          const SizedBox(height: 16),
          const Text(
            'Journaux de synchronisation',
            style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white70),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.black26,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _sync.logs.isEmpty ? 'Aucun journal pour le moment.' : _sync.logs.join('\n'),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(String label, String value, Color color) {
    return Column(
      children: [
        Text(
          value,
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color),
        ),
        const SizedBox(height: 4),
        Text(label, style: const TextStyle(fontSize: 12, color: Colors.white60)),
      ],
    );
  }
}
