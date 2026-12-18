import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Widgets/AlertDialogBuilder.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

/// Opens native or Flutter settings for [source], showing a non-crashing message when unavailable.
Future<void> openExtensionSettings(BuildContext context, Source source) async {
  try {
    if (source is CSource && !source.hasSettings) {
      if (context.mounted) {
        snackString("Source doesn't have any settings", c: context);
      }
      return;
    }

    final methods = source.methods;
    if (methods is CloudStreamSourceMethods) {
      final opened = await methods.openNativeSettings();
      if (!opened && context.mounted) {
        snackString("Source doesn't have any settings", c: context);
      }
      return;
    }

    final preference = await methods.getPreference();
    if (preference.isEmpty) {
      if (context.mounted) {
        snackString("Source doesn't have any settings", c: context);
      }
      return;
    }

    if (!context.mounted) return;

    navigateToPage(
      context,
      SourcePreferenceScreen(source: source, preference: preference),
    );
  } catch (e) {
    if (context.mounted) {
      snackString("Failed to load settings: $e", c: context);
    }
  }
}

class SourcePreferenceScreen extends StatefulWidget {
  final Source source;
  final List<SourcePreference> preference;

  const SourcePreferenceScreen({
    super.key,
    required this.source,
    required this.preference,
  });

  @override
  State<SourcePreferenceScreen> createState() => _SourcePreferenceScreenState();
}

class _SourcePreferenceScreenState extends State<SourcePreferenceScreen> {
  Rx<List<SourcePreference>?> preference = Rx(null);

  @override
  void initState() {
    super.initState();
    loadPreferences();
  }

  Future<void> loadPreferences() async {
    try {
      final loaded = await widget.source.methods.getPreference();
      if (!mounted) return;
      preference.value = loaded;
      setState(() {});
    } catch (_) {
      if (!mounted) return;
      preference.value = const [];
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;

    Text titleText(String text) {
      return Text(
        text,
        style: TextStyle(
          fontFamily: 'Poppins',
          fontWeight: FontWeight.bold,
          fontSize: 16,
          color: theme.primary,
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }

    Text subtitleText(String text) {
      return Text(
        text,
        style: TextStyle(
          fontFamily: 'Poppins',
          fontSize: 14,
          color: theme.onSurfaceVariant,
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Text(
          "${widget.source.name} Settings",
          style: TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.bold,
            fontSize: 16,
            color: theme.primary,
          ),
        ),
        iconTheme: IconThemeData(color: theme.primary),
      ),
      body: Obx(() {
        final prefs = preference.value;

        if (prefs == null) {
          return const Center(child: CircularProgressIndicator());
        }

        if (prefs.isEmpty) {
          return const Center(child: Text("Source doesn't have any settings"));
        }

        return ListView.builder(
          itemCount: prefs.length,
          itemBuilder: (context, index) {
            final pref = prefs[index];

            switch (pref.type) {
              /// CHECKBOX
              case 'checkbox':
                final p = pref.checkBoxPreference!;
                return CheckboxListTile(
                  title: titleText(p.title ?? ''),
                  subtitle: p.summary != null ? subtitleText(p.summary!) : null,
                  value: p.value ?? false,
                  onChanged: (val) async {
                    p.value = val;
                    await widget.source.methods.setPreference(pref, val);
                    await loadPreferences();
                  },
                );

              /// SWITCH
              case 'switch':
                final p = pref.switchPreferenceCompat!;
                return SwitchListTile(
                  title: titleText(p.title ?? ''),
                  subtitle: p.summary != null ? subtitleText(p.summary!) : null,
                  value: p.value ?? false,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  onChanged: (val) async {
                    p.value = val;
                    await widget.source.methods.setPreference(pref, val);
                    await loadPreferences();
                  },
                );

              /// LIST
              case 'list':
                final p = pref.listPreference!;

                final entries = p.entries ?? [];
                final entryValues = p.entryValues ?? [];

                int selectedIndex = 0;

                if (p.value != null && entryValues.contains(p.value)) {
                  selectedIndex = entryValues.indexOf(p.value!);
                } else if (p.valueIndex != null &&
                    p.valueIndex! >= 0 &&
                    p.valueIndex! < entryValues.length) {
                  selectedIndex = p.valueIndex!;
                }

                final entry =
                    entries.isNotEmpty && selectedIndex < entries.length
                    ? entries[selectedIndex]
                    : null;

                final summary = p.summary ?? '';

                final subtitle = summary == entry
                    ? summary
                    : (entry != null ? '$summary ($entry)' : summary);

                return ListTile(
                  title: titleText(p.title ?? ''),
                  subtitle: subtitleText(subtitle),
                  onTap: () {
                    AlertDialogBuilder(context)
                      ..setTitle(p.title ?? '')
                      ..singleChoiceItems(entries, selectedIndex, (
                        int index,
                      ) async {
                        final newValue = entryValues[index];
                        p.value = newValue;
                        await widget.source.methods.setPreference(
                          pref,
                          newValue,
                        );
                        await loadPreferences();
                      })
                      ..show();
                  },
                );

              /// MULTI SELECT
              case 'multi_select':
                final p = pref.multiSelectListPreference!;

                final subtitle = (p.entries ?? [])
                    .asMap()
                    .entries
                    .where(
                      (e) => p.values?.contains(p.entryValues?[e.key]) ?? false,
                    )
                    .map((e) => e.value)
                    .join(", ");

                return ListTile(
                  title: titleText(p.title ?? ''),
                  subtitle: subtitleText(
                    p.summary?.isNotEmpty == true ? p.summary! : subtitle,
                  ),
                  onTap: () {
                    final newValues = List<String>.from(p.values ?? const []);

                    AlertDialogBuilder(context)
                      ..setTitle(p.title ?? '')
                      ..multiChoiceItems(
                        p.entries ?? [],
                        p.entryValues
                            ?.map((v) => p.values?.contains(v) ?? false)
                            .toList(),
                        (checked) {
                          newValues.clear();
                          for (int i = 0; i < checked.length; i++) {
                            if (checked[i]) {
                              final value = p.entryValues?[i];
                              if (value != null) newValues.add(value);
                            }
                          }
                        },
                      )
                      ..setPositiveButton('OK', () async {
                        p.values = newValues.toList();
                        await widget.source.methods.setPreference(
                          pref,
                          newValues.toList(),
                        );
                        await loadPreferences();
                      })
                      ..setNegativeButton("Cancel", () {})
                      ..show();
                  },
                );

              /// TEXT
              case 'text':
                final p = pref.editTextPreference!;

                final isPassword =
                    pref.key?.toLowerCase().contains("password") ?? false;

                final displayText = isPassword
                    ? "•" * (p.value ?? p.text ?? '').length
                    : (p.summary ?? p.value ?? p.text ?? '');

                return ListTile(
                  title: titleText(p.title ?? ''),
                  subtitle: subtitleText(displayText),
                  onTap: () {
                    var value = p.value ?? p.text ?? '';

                    AlertDialogBuilder(context)
                      ..setTitle(p.dialogTitle ?? p.title ?? '')
                      ..setMessage(p.dialogMessage ?? '')
                      ..setCustomView(
                        TextFormField(
                          initialValue: value,
                          obscureText: isPassword,
                          onChanged: (val) => value = val,
                        ),
                      )
                      ..setPositiveButton('OK', () async {
                        p.value = value;
                        await widget.source.methods.setPreference(pref, value);
                        await loadPreferences();
                      })
                      ..setNegativeButton("Cancel", () {})
                      ..show();
                  },
                );

              default:
                return ListTile(
                  title: Text(pref.key ?? 'Unknown Preference'),
                  subtitle: Text('Unsupported preference type ${pref.type}'),
                );
            }
          },
        );
      }),
    );
  }
}
