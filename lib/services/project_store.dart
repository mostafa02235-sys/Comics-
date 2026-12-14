import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';

/// Stores every project locally as a folder with a `project.json` file and
/// the page images. Original images are never modified.
class ProjectStore extends ChangeNotifier {
  ProjectStore._(this.root);

  final Directory root;
  final List<Project> projects = [];
  final Map<String, Timer> _pendingSaves = {};
  bool loaded = false;

  static Future<ProjectStore> open({Directory? rootOverride}) async {
    final base = rootOverride ?? await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/comics_studio/projects');
    await dir.create(recursive: true);
    final store = ProjectStore._(dir);
    await store._loadAll();
    return store;
  }

  Directory projectDir(String projectId) => Directory('${root.path}/$projectId');

  /// Absolute path of a file stored relative to a project folder.
  String abs(Project p, String relative) => '${root.path}/${p.id}/$relative';

  Future<void> _loadAll() async {
    projects.clear();
    if (await root.exists()) {
      await for (final e in root.list()) {
        if (e is! Directory) continue;
        final f = File('${e.path}/project.json');
        if (!await f.exists()) continue;
        try {
          final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
          projects.add(Project.fromJson(j));
        } catch (err) {
          // Try the backup written before the last save.
          final bak = File('${e.path}/project.json.bak');
          if (await bak.exists()) {
            try {
              final j = jsonDecode(await bak.readAsString())
                  as Map<String, dynamic>;
              projects.add(Project.fromJson(j));
            } catch (_) {}
          }
        }
      }
    }
    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    loaded = true;
    notifyListeners();
  }

  Project? byId(String id) {
    for (final p in projects) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<Project> create(String name) async {
    final p = Project(name: name.trim().isEmpty ? 'Untitled' : name.trim());
    p.chapters.add(Chapter(name: 'Chapter 1'));
    await projectDir(p.id).create(recursive: true);
    projects.insert(0, p);
    await saveNow(p);
    notifyListeners();
    return p;
  }

  Future<void> rename(Project p, String name) async {
    if (name.trim().isEmpty) return;
    p.name = name.trim();
    await saveNow(p);
    notifyListeners();
  }

  Future<void> delete(Project p) async {
    _pendingSaves.remove(p.id)?.cancel();
    try {
      await _saving[p.id];
    } catch (_) {}
    projects.removeWhere((e) => e.id == p.id);
    notifyListeners();
    final d = projectDir(p.id);
    if (await d.exists()) await d.delete(recursive: true);
  }

  /// Debounced autosave; call after every edit.
  void touch(Project p, {Duration delay = const Duration(milliseconds: 700)}) {
    p.updatedAt = DateTime.now();
    _pendingSaves[p.id]?.cancel();
    _pendingSaves[p.id] = Timer(delay, () {
      _pendingSaves.remove(p.id);
      saveNow(p).catchError((Object e) => debugPrint('Autosave failed: $e'));
    });
    notifyListeners();
  }

  /// Writes every pending change and waits for saves already in progress.
  Future<void> flushAll() async {
    final ids = _pendingSaves.keys.toList();
    for (final id in ids) {
      _pendingSaves.remove(id)?.cancel();
      final p = byId(id);
      if (p != null) saveNow(p).ignore();
    }
    final inflight = _saving.values.toList();
    for (final f in inflight) {
      try {
        await f;
      } catch (_) {}
    }
  }

  final Map<String, Future<void>> _saving = {};

  /// Saves are serialised per project so an older snapshot can never
  /// overwrite a newer one and readers never see a half-finished save.
  Future<void> saveNow(Project p) {
    final prev = _saving[p.id] ?? Future<void>.value();
    final next = prev.catchError((Object _) {}).then((_) => _write(p));
    _saving[p.id] = next;
    next.whenComplete(() {
      if (identical(_saving[p.id], next)) _saving.remove(p.id);
    }).ignore();
    return next;
  }

  /// Atomic write: temp file + rename, keeping the previous file as backup.
  Future<void> _write(Project p) async {
    final dir = projectDir(p.id);
    await dir.create(recursive: true);
    final json = jsonEncode(p.toJson());
    final f = File('${dir.path}/project.json');
    final tmp = File('${dir.path}/project.json.tmp');
    await tmp.writeAsString(json, flush: true);
    if (await f.exists()) {
      try {
        await f.copy('${dir.path}/project.json.bak');
      } catch (_) {}
    }
    await tmp.rename(f.path);
  }

  /// Removes image files that are no longer referenced by any page
  /// (e.g. cleaned versions dropped from the undo history).
  Future<void> collectGarbage(Project p) async {
    final used = <String>{};
    for (final c in p.chapters) {
      for (final pg in c.pages) {
        used.add(pg.originalFile);
        used.addAll(pg.cleanVersions);
        // Text mask layer saved next to each version.
        used.addAll(pg.cleanVersions.map((v) => v.replaceFirst('.png', '_mask.png')));
      }
    }
    try {
      final alt = Directory('${projectDir(p.id).path}/tmp_alt');
      if (await alt.exists()) await alt.delete(recursive: true);
    } catch (_) {}
    final pagesDir = Directory('${projectDir(p.id).path}/pages');
    if (!await pagesDir.exists()) return;
    await for (final e in pagesDir.list(recursive: true)) {
      if (e is! File) continue;
      final rel = e.path.substring(projectDir(p.id).path.length + 1);
      if (!used.contains(rel)) {
        try {
          await e.delete();
        } catch (_) {}
      }
    }
  }
}
