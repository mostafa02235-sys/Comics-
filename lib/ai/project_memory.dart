import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// A character the translator should keep consistent.
class CharacterEntry {
  String name; // English name as it appears in the comic
  String arabic; // how the name is written in Arabic
  String notes; // personality, way of speaking, relationships
  bool locked; // edited by the user: the AI must not change it

  CharacterEntry(this.name, this.arabic, [this.notes = '', this.locked = false]);

  Map<String, dynamic> toJson() => {'n': name, 'a': arabic, 'o': notes, 'l': locked};
  factory CharacterEntry.fromJson(Map<String, dynamic> j) => CharacterEntry(
      j['n'] as String? ?? '', j['a'] as String? ?? '', j['o'] as String? ?? '', j['l'] as bool? ?? false);
}

/// A recurring term (place, item, technique, catch-phrase…).
class TermEntry {
  String source;
  String arabic;
  bool locked;
  TermEntry(this.source, this.arabic, [this.locked = false]);
  Map<String, dynamic> toJson() => {'s': source, 'a': arabic, 'l': locked};
  factory TermEntry.fromJson(Map<String, dynamic> j) =>
      TermEntry(j['s'] as String? ?? '', j['a'] as String? ?? '', j['l'] as bool? ?? false);
}

/// A translated line remembered for this project.
class LineEntry {
  String arabic;
  bool approved; // confirmed or edited by the user
  LineEntry(this.arabic, this.approved);
  Map<String, dynamic> toJson() => {'a': arabic, 'ok': approved};
  factory LineEntry.fromJson(dynamic j) => j is Map
      ? LineEntry(j['a']?.toString() ?? '', j['ok'] as bool? ?? false)
      : LineEntry(j.toString(), false);
}

/// A manual correction: what the machine wrote and what the editor chose.
class Correction {
  final String source;
  final String machine;
  final String corrected;
  const Correction(this.source, this.machine, this.corrected);
  Map<String, dynamic> toJson() => {'s': source, 'm': machine, 'c': corrected};
  factory Correction.fromJson(Map<String, dynamic> j) =>
      Correction(j['s'] as String? ?? '', j['m'] as String? ?? '', j['c'] as String? ?? '');
}

/// Persistent translation memory of one project: characters, relationships,
/// terminology, the story so far and every translated line. Stored next to
/// the project's pages in `memory.json` so it travels with the project.
class ProjectMemory extends ChangeNotifier {
  ProjectMemory._(this.file);
  final File file;

  final List<CharacterEntry> characters = [];
  final List<TermEntry> terms = [];
  final Map<String, LineEntry> lines = {};
  final List<Correction> corrections = [];
  String story = '';

  static const _maxStory = 1600;
  static const _maxLines = 6000;

  static Future<ProjectMemory> load(String path) async {
    final m = ProjectMemory._(File(path));
    try {
      if (await m.file.exists()) {
        m._fromJson(jsonDecode(await m.file.readAsString()) as Map<String, dynamic>);
      }
    } catch (_) {
      // A damaged memory file must never block the project; start fresh.
    }
    return m;
  }

  void _fromJson(Map<String, dynamic> j) {
    characters
      ..clear()
      ..addAll((j['characters'] as List? ?? [])
          .map((e) => CharacterEntry.fromJson((e as Map).cast<String, dynamic>())));
    terms
      ..clear()
      ..addAll((j['terms'] as List? ?? [])
          .map((e) => TermEntry.fromJson((e as Map).cast<String, dynamic>())));
    lines.clear();
    (j['lines'] as Map? ?? {}).forEach((k, v) => lines[k.toString()] = LineEntry.fromJson(v));
    story = j['story'] as String? ?? '';
    corrections
      ..clear()
      ..addAll((j['corrections'] as List? ?? [])
          .map((e) => Correction.fromJson((e as Map).cast<String, dynamic>())));
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'characters': characters.map((c) => c.toJson()).toList(),
        'terms': terms.map((t) => t.toJson()).toList(),
        'lines': lines.map((k, v) => MapEntry(k, v.toJson())),
        'story': story,
        'corrections': corrections.map((c) => c.toJson()).toList(),
      };

  Timer? _timer;
  Future<void>? _writing;

  void _changed() {
    notifyListeners();
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 600), save);
  }

  /// Writes the memory atomically (temp file + rename).
  Future<void> save() {
    _timer?.cancel();
    final prev = _writing ?? Future<void>.value();
    final next = prev.then((_) async {
      try {
        // The project may have been deleted meanwhile: never recreate it.
        if (!await file.parent.exists()) return;
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(toJson()));
        await tmp.rename(file.path);
      } catch (_) {}
    });
    _writing = next;
    return next;
  }

  static String key(String source) => source
      .toLowerCase()
      .replaceAll(RegExp(r"[^a-z0-9' ]"), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  LineEntry? lookup(String source) {
    final k = key(source);
    return k.isEmpty ? null : lines[k];
  }

  void rememberLine(String source, String arabic, {required bool approved}) {
    final k = key(source);
    final a = arabic.trim();
    if (k.isEmpty || a.isEmpty) return;
    final old = lines[k];
    // Never let a machine draft overwrite a line the user approved.
    if (old != null && old.approved && !approved) return;
    if (old != null && old.arabic == a && old.approved == approved) return;
    lines.remove(k);
    lines[k] = LineEntry(a, approved);
    while (lines.length > _maxLines) {
      lines.remove(lines.keys.first);
    }
    _changed();
  }

  void forgetLine(String key) {
    if (lines.remove(key) != null) _changed();
  }

  /// Remembers how the editor corrected a machine translation; recent
  /// corrections are shown to the AI as examples of the preferred style.
  /// (This is prompt context, not model training.)
  void addCorrection(String source, String machine, String corrected) {
    final m = machine.trim(), c = corrected.trim();
    if (m.isEmpty || c.isEmpty || m == c) return;
    corrections.removeWhere((x) => key(x.source) == key(source));
    corrections.add(Correction(source.trim(), m, c));
    while (corrections.length > 80) {
      corrections.removeAt(0);
    }
    _changed();
  }

  CharacterEntry? character(String name) {
    final n = name.trim().toLowerCase();
    for (final c in characters) {
      if (c.name.toLowerCase() == n) return c;
    }
    return null;
  }

  /// Adds or updates a character. AI suggestions never override fields the
  /// user locked, and only fill notes that are still empty or extend them.
  void upsertCharacter(String name, String arabic, String notes, {bool byUser = false}) {
    final n = name.trim();
    if (n.isEmpty || n.length > 40) return;
    final existing = character(n);
    if (existing == null) {
      characters.add(CharacterEntry(n, arabic.trim(), notes.trim(), byUser));
    } else if (byUser) {
      existing
        ..name = n
        ..arabic = arabic.trim()
        ..notes = notes.trim()
        ..locked = true;
    } else if (!existing.locked) {
      if (existing.arabic.isEmpty && arabic.trim().isNotEmpty) existing.arabic = arabic.trim();
      final add = notes.trim();
      if (add.isNotEmpty && !existing.notes.contains(add)) {
        final merged = existing.notes.isEmpty ? add : '${existing.notes}; $add';
        existing.notes = merged.length > 300 ? merged.substring(merged.length - 300) : merged;
      }
    } else {
      return;
    }
    _changed();
  }

  void removeCharacter(CharacterEntry c) {
    characters.remove(c);
    _changed();
  }

  void upsertTerm(String source, String arabic, {bool byUser = false}) {
    final s = source.trim();
    final a = arabic.trim();
    if (s.isEmpty || a.isEmpty || s.length > 60) return;
    for (final t in terms) {
      if (t.source.toLowerCase() == s.toLowerCase()) {
        if (t.locked && !byUser) return;
        if (t.arabic == a && t.locked == (byUser || t.locked)) return;
        t
          ..arabic = a
          ..locked = byUser || t.locked;
        _changed();
        return;
      }
    }
    terms.add(TermEntry(s, a, byUser));
    _changed();
  }

  void removeTerm(TermEntry t) {
    terms.remove(t);
    _changed();
  }

  /// Appends a short scene summary to the rolling story notes.
  void addScene(String summary) {
    final s = summary.trim();
    if (s.isEmpty || story.endsWith(s)) return;
    story = story.isEmpty ? s : '$story\n$s';
    if (story.length > _maxStory) story = story.substring(story.length - _maxStory);
    _changed();
  }

  void setStory(String s) {
    story = s.trim();
    _changed();
  }

  void clearLines() {
    lines.clear();
    _changed();
  }
}

/// Opens (and caches) the memory of each project.
class ProjectMemoryStore {
  final String Function(String projectId) pathFor;
  final Map<String, Future<ProjectMemory>> _open = {};

  ProjectMemoryStore(this.pathFor);

  Future<ProjectMemory> of(String projectId) =>
      _open.putIfAbsent(projectId, () => ProjectMemory.load(pathFor(projectId)));

  /// Drops a deleted project's memory from the cache.
  void forget(String projectId) => _open.remove(projectId);

  Future<void> flushAll() async {
    for (final f in _open.values) {
      await (await f).save();
    }
  }
}
