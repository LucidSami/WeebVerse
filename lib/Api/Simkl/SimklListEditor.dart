import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../DataClass/Media.dart';
import '../../Functions/Function.dart';
import '../../Widgets/CustomBottomDialog.dart';
import '../../Widgets/DropdownMenu.dart';
import 'SimklSyncManager.dart';

class SimklListEditorDialog extends StatefulWidget {
  final Media media;
  final bool isCompact;

  const SimklListEditorDialog({
    super.key,
    required this.media,
    this.isCompact = true,
  });

  @override
  State<SimklListEditorDialog> createState() => _SimklListEditorDialogState();
}

class _SimklListEditorDialogState extends State<SimklListEditorDialog> {
  static const List<String> _displayStatuses = [
    'PLAN TO WATCH',
    'WATCHING',
    'COMPLETED',
    'ON HOLD',
    'DROPPED',
  ];

  late String _status;
  late double _score;
  late int _season;
  late TextEditingController _episodeController;
  bool _saving = false;

  static String _toDisplayStatus(String? internal) {
    switch (internal?.toUpperCase()) {
      case 'CURRENT':
      case 'WATCHING':
        return 'WATCHING';
      case 'COMPLETED':
        return 'COMPLETED';
      case 'PAUSED':
      case 'ON HOLD':
        return 'ON HOLD';
      case 'DROPPED':
        return 'DROPPED';
      case 'PLANNING':
      case 'PLAN TO WATCH':
      default:
        return 'PLAN TO WATCH';
    }
  }

  static String _toInternalStatus(String display) {
    switch (display) {
      case 'WATCHING':
        return 'CURRENT';
      case 'COMPLETED':
        return 'COMPLETED';
      case 'ON HOLD':
        return 'PAUSED';
      case 'DROPPED':
        return 'DROPPED';
      case 'PLAN TO WATCH':
      default:
        return 'PLANNING';
    }
  }

  @override
  void initState() {
    super.initState();
    final m = widget.media;
    _status = _toDisplayStatus(m.userStatus);
    _score = (m.userScore ?? 0).clamp(0, 10).toDouble();
    _season = (m.userSeason != null && m.userSeason! > 0) ? m.userSeason! : 1;
    _episodeController = TextEditingController(
      text: (m.userProgress ?? 0).toString(),
    );
  }

  @override
  void dispose() {
    _episodeController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final m = widget.media;
    final nextStatus = _toInternalStatus(_status);
    final nextScore = _score.round();
    final nextProgress = m.isSimklMovie
        ? (nextStatus == 'COMPLETED' ? 1 : 0)
        : (int.tryParse(_episodeController.text.trim()) ?? 0);
    final nextSeason = m.isSimklMovie ? m.userSeason : _season;

    final ok = await SimklSyncManager.instance.syncEditList(
      m,
      userStatus: nextStatus,
      userScore: nextScore,
      userSeason: nextSeason,
      userProgress: nextProgress,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    Navigator.pop(context);
    snackString(ok ? 'Updated on Simkl' : 'Failed to update Simkl list');
  }

  Future<void> _delete() async {
    if (_saving) return;
    setState(() => _saving = true);
    final ok = await SimklSyncManager.instance.syncDeleteFromList(widget.media);
    if (!mounted) return;
    setState(() => _saving = false);
    Navigator.pop(context);
    snackString(ok ? 'Removed from Simkl' : 'Failed to remove from Simkl');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    final media = widget.media;
    final maxSeasons = (media.totalSeasons != null && media.totalSeasons! > 0)
        ? media.totalSeasons!
        : (_season > 1 ? _season : 10);

    return CustomBottomDialog(
      title: media.isSimklMovie ? 'Movie Tracker (Simkl)' : 'Series Tracker (Simkl)',
      viewList: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              buildDropdownMenu<String>(
                labelText: 'Status',
                currentValue: _status,
                options: _displayStatuses,
                labelBuilder: (s) => s,
                onChanged: (val) => setState(() => _status = val),
              ),
              const SizedBox(height: 12),
              if (media.isSimklMovie) ...[
                SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  title: const Text(
                    'Watched Movie',
                    style: TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.w600),
                  ),
                  value: _status == 'COMPLETED',
                  onChanged: (v) {
                    setState(() {
                      _status = v ? 'COMPLETED' : 'PLAN TO WATCH';
                    });
                  },
                ),
              ] else ...[
                Row(
                  children: [
                    Expanded(
                      child: buildDropdownMenu<int>(
                        padding: EdgeInsets.zero,
                        labelText: 'Season',
                        currentValue: _season,
                        options: List.generate(maxSeasons, (i) => i + 1),
                        labelBuilder: (s) => 'Season $s',
                        onChanged: (val) => setState(() => _season = val),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _episodeController,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: InputDecoration(
                          labelText: 'Episode',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.remove_rounded, size: 18),
                                onPressed: () {
                                  final cur =
                                      int.tryParse(_episodeController.text) ?? 0;
                                  if (cur > 0) {
                                    _episodeController.text = (cur - 1).toString();
                                  }
                                },
                              ),
                              IconButton(
                                icon: const Icon(Icons.add_rounded, size: 18),
                                onPressed: () {
                                  final cur =
                                      int.tryParse(_episodeController.text) ?? 0;
                                  _episodeController.text = (cur + 1).toString();
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Rating',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    _score == 0 ? 'Unrated' : '${_score.round()} / 10',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontWeight: FontWeight.bold,
                      color: theme.primary,
                    ),
                  ),
                ],
              ),
              Slider(
                min: 0,
                max: 10,
                divisions: 10,
                value: _score,
                label: _score.round().toString(),
                onChanged: (v) => setState(() => _score = v),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  if (media.userStatus != null) ...[
                    OutlinedButton.icon(
                      onPressed: _saving ? null : _delete,
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text('Remove'),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.check_rounded),
                      label: Text(_saving ? 'Saving...' : 'Save to Simkl'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ],
    );
  }
}
