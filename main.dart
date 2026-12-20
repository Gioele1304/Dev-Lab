import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

const categories = ['Codice', 'Datasheet', 'README', 'Mappa'];
const bgTop = Color(0xFF100A18);
const bgBottom = Color(0xFF291044);
const defaultAccent = Color(0xFFB77AFF);

final ValueNotifier<Color> accentColor = ValueNotifier(defaultAccent);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppSettings.load();
  await ArchiveDb.instance.db;
  runApp(const DevLabApp());
}

class AppSettings {
  static SharedPreferences? _prefs;

  static Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    final savedColor = _prefs!.getInt('accent');
    if (savedColor != null) {
      accentColor.value = Color(savedColor);
    }
  }

  static Future<void> setAccent(Color color) async {
    accentColor.value = color;
    await _prefs?.setInt('accent', color.value);
  }

  static String get pcAddress => _prefs?.getString('pc_address') ?? '';

  static Future<void> setPcAddress(String address) async {
    await _prefs?.setString('pc_address', address);
  }
}

class DevLabApp extends StatelessWidget {
  const DevLabApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Color>(
      valueListenable: accentColor,
      builder: (context, accent, _) {
        return MaterialApp(
          title: 'Dev-Lab',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            brightness: Brightness.dark,
            scaffoldBackgroundColor: bgTop,
            colorScheme: ColorScheme.fromSeed(
              seedColor: accent,
              brightness: Brightness.dark,
            ),
            useMaterial3: true,
          ),
          home: const HomePage(),
        );
      },
    );
  }
}

class ArchiveDb {
  ArchiveDb._();

  static final instance = ArchiveDb._();
  Database? _db;

  Future<Database> get db async {
    if (_db != null) return _db!;

    final folder = await getApplicationDocumentsDirectory();

    _db = await openDatabase(
      p.join(folder.path, 'pocket_dev_lab.db'),
      version: 2,
      onCreate: (database, version) async {
        await database.execute('''
          CREATE TABLE projects (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL
          )
        ''');

        await database.execute('''
          CREATE TABLE files (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            project_id INTEGER NOT NULL,
            category TEXT NOT NULL,
            name TEXT NOT NULL,
            path TEXT NOT NULL
          )
        ''');
      },
      onUpgrade: (database, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await database.execute('''
            CREATE TABLE IF NOT EXISTS files (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              project_id INTEGER NOT NULL,
              category TEXT NOT NULL,
              name TEXT NOT NULL,
              path TEXT NOT NULL
            )
          ''');
        }
      },
    );

    return _db!;
  }

  Future<List>> projects() async {
    return (await db).query('projects', orderBy: 'id DESC');
  }

  Future<int> addProject(String title) async {
    return (await db).insert('projects', {'title': title});
  }

  Future<void> renameProject(int id, String title) async {
    await (await db).update(
      'projects',
      {'title': title},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> deleteProject(int id) async {
    final database = await db;

    await database.transaction((txn) async {
      final rows = await txn.query(
        'files',
        columns: ['path'],
        where: 'project_id = ?',
        whereArgs: [id],
      );

      for (final row in rows) {
        final file = File(row['path'] as String);
        if (await file.exists()) {
          await file.delete();
        }
      }

      await txn.delete(
        'files',
        where: 'project_id = ?',
        whereArgs: [id],
      );

      await txn.delete(
        'projects',
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  Future<List>> files(
    int projectId,
    String category,
  ) async {
    return (await db).query(
      'files',
      where: 'project_id = ? AND category = ?',
      whereArgs: [projectId, category],
      orderBy: 'id DESC',
    );
  }

  Future<List>> allFiles() async {
    return (await db).query('files', orderBy: 'id ASC');
  }

  Future<void> addFile({
    required int projectId,
    required String category,
    required String name,
    required String path,
  }) async {
    await (await db).insert('files', {
      'project_id': projectId,
      'category': category,
      'name': name,
      'path': path,
    });
  }

  Future<void> renameFile(int id, String name) async {
    await (await db).update(
      'files',
      {'name': name},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> deleteFile(int id, String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }

    await (await db).delete(
      'files',
      where: 'id = ?',
      whereArgs: [id],
    );
  }
}

class BackupService {
  static Future<String> createAndSend(String address) async {
    var host = address.trim();

    if (host.isEmpty) {
      throw Exception('Inserisci l’indirizzo del PC.');
    }

    if (!host.startsWith('http://') && !host.startsWith('https://')) {
      host = 'http://$host';
    }

    if (!host.endsWith('/backup')) {
      host = '${host.replaceFirst(RegExp(r'/+$'), '')}/backup';
    }

    final uri = Uri.tryParse(host);
    if (uri == null || uri.host.isEmpty) {
      throw Exception('Indirizzo del PC non valido.');
    }

    final archive = Archive();
    final documents = await getApplicationDocumentsDirectory();
    final dbFile = File(p.join(documents.path, 'pocket_dev_lab.db'));

    if (await dbFile.exists()) {
      final bytes = await dbFile.readAsBytes();
      archive.addFile(ArchiveFile('pocket_dev_lab.db', bytes.length, bytes));
    }

    final rows = await ArchiveDb.instance.allFiles();

    for (final row in rows) {
      final source = File(row['path'] as String);
      if (!await source.exists()) continue;

      final bytes = await source.readAsBytes();
      archive.addFile(
        ArchiveFile(
          'files/project_${row['project_id']}/${row['category']}/'
          '${p.basename(source.path)}',
          bytes.length,
          bytes,
        ),
      );
    }

    final zipped = ZipEncoder().encode(archive);
    if (zipped == null || zipped.isEmpty) {
      throw Exception('Non è stato possibile creare il file ZIP.');
    }

    final response = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/zip'},
          body: Uint8List.fromList(zipped),
        )
        .timeout(const Duration(seconds: 60));

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Errore del ricevitore PC: HTTP ${response.statusCode}.',
      );
    }

    return response.body.isEmpty ? 'Backup inviato.' : response.body;
  }
}

class LabBackground extends StatelessWidget {
  const LabBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Color>(
      valueListenable: accentColor,
      builder: (context, accent, _) {
        return Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [bgTop, Color(0xFF1C1029), bgBottom],
            ),
          ),
          child: Stack(
            children: [
              Positioned(top: -100, right: -80, child: _glow(260, accent)),
              Positioned(bottom: -130, left: -100, child: _glow(300, accent)),
              SafeArea(child: child),
            ],
          ),
        );
      },
    );
  }

  Widget _glow(double size, Color color) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.22),
      ),
    );
  }
}

class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Color>(
      valueListenable: accentColor,
      builder: (context, accent, _) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Material(
              color: Colors.white.withValues(alpha: 0.075),
              child: InkWell(
                onTap: onTap,
                child: Container(
                  padding: padding,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: accent.withValues(alpha: 0.30)),
                  ),
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class AccentIcon extends StatelessWidget {
  const AccentIcon(this.icon, {super.key, this.size = 24});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Color>(
      valueListenable: accentColor,
      builder: (context, color, _) => Icon(icon, color: color, size: size),
    );
  }
}

Future<String?> askText(
  BuildContext context, {
  required String title,
  String initial = '',
  String hint = '',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _TextPromptDialog(
      title: title,
      initial: initial,
      hint: hint,
    ),
  );
}

class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.initial,
    required this.hint,
  });

  final String title;
  final String initial;
  final String hint;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial);
  }

  void _save() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(hintText: widget.hint),
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Annulla'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('Salva'),
        ),
      ],
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Future<List>> _load() {
    return ArchiveDb.instance.projects();
  }

  Future<void> _createProject() async {
    final title = await askText(
      context,
      title: 'Nuovo progetto',
      hint: 'Titolo',
    );

    if (title == null || title.isEmpty) return;

    await ArchiveDb.instance.addProject(title);
    if (mounted) setState(() {});
  }

  Future<void> _renameProject(int id, String oldTitle) async {
    final title = await askText(
      context,
      title: 'Rinomina progetto',
      initial: oldTitle,
    );

    if (title == null || title.isEmpty) return;

    await ArchiveDb.instance.renameProject(id, title);
    if (mounted) setState(() {});
  }

  Future<void> _deleteProject(int id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminare il progetto?'),
        content: const Text(
          'Verranno eliminati anche i file salvati nel progetto.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annulla'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Elimina'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    await ArchiveDb.instance.deleteProject(id);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return LabBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: const Text(
            'Dev-Lab',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          actions: [
            IconButton(
              tooltip: 'Impostazioni',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const SettingsPage(),
                  ),
                );
              },
            ),
          ],
        ),
        body: FutureBuilder<List>>(
          future: _load(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text('Errore: ${snapshot.error}'));
            }

            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }

            final projects = snapshot.data!;

            if (projects.isEmpty) {
              return const Center(
                child: Text('Crea un progetto con il pulsante +.'),
              );
            }

            return GridView.builder(
              padding: const EdgeInsets.all(16),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 240,
                mainAxisExtent: 155,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              itemCount: projects.length,
              itemBuilder: (context, index) {
                final row = projects[index];
                final id = row['id'] as int;
                final title = row['title'] as String;

                return GlassCard(
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ProjectPage(
                          projectId: id,
                          title: title,
                        ),
                      ),
                    ).then((_) {
                      if (mounted) setState(() {});
                    });
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const AccentIcon(Icons.memory, size: 28),
                          const Spacer(),
                          PopupMenuButton<String>(
                            onSelected: (value) {
                              if (value == 'rename') {
                                _renameProject(id, title);
                              } else if (value == 'delete') {
                                _deleteProject(id);
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: 'rename',
                                child: Text('Rinomina'),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Text('Elimina'),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const Spacer(),
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
        floatingActionButton: FloatingActionButton(
          onPressed: _createProject,
          child: const Icon(Icons.add),
        ),
      ),
    );
  }
}

class ProjectPage extends StatelessWidget {
  const ProjectPage({
    super.key,
    required this.projectId,
    required this.title,
  });

  final int projectId;
  final String title;

  static const icons = {
    'Codice': Icons.code,
    'Datasheet': Icons.description_outlined,
    'README': Icons.menu_book_outlined,
    'Mappa': Icons.account_tree_outlined,
  };

  @override
  Widget build(BuildContext context) {
    return LabBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        body: GridView.count(
          padding: const EdgeInsets.all(16),
          crossAxisCount: 2,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          childAspectRatio: 1.15,
          children: categories.map((category) {
            return GlassCard(
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => FileCategoryPage(
                      projectId: projectId,
                      category: category,
                    ),
                  ),
                );
              },
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AccentIcon(icons[category]!, size: 38),
                  const SizedBox(height: 12),
                  Text(category, style: const TextStyle(fontSize: 17)),
                ],
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}

class FileCategoryPage extends StatefulWidget {
  const FileCategoryPage({
    super.key,
    required this.projectId,
    required this.category,
  });

  final int projectId;
  final String category;

  @override
  State<FileCategoryPage> createState() => _FileCategoryPageState();
}

class _FileCategoryPageState extends State<FileCategoryPage> {
  Future<List>> _load() {
    return ArchiveDb.instance.files(widget.projectId, widget.category);
  }

  void _message(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text)),
    );
  }

  Future<void> _importFile() async {
    try {
      final picked = await FilePicker.pickFile();
      if (picked == null) return;

      final bytes = await picked.readAsBytes();

      final name = await askText(
        context,
        title: 'Nome del file nell’app',
        initial: p.basenameWithoutExtension(picked.name),
        hint: 'Nome visualizzato',
      );

      if (!mounted || name == null || name.isEmpty) return;

      final root = await getApplicationDocumentsDirectory();
      final folder = Directory(
        p.join(root.path, 'projects', '${widget.projectId}', widget.category),
      );
      await folder.create(recursive: true);

      final destination = File(
        p.join(
          folder.path,
          '${DateTime.now().millisecondsSinceEpoch}_'
          '${p.basename(picked.name)}',
        ),
      );

      await destination.writeAsBytes(bytes, flush: true);

      await ArchiveDb.instance.addFile(
        projectId: widget.projectId,
        category: widget.category,
        name: name,
        path: destination.path,
      );

      if (mounted) setState(() {});
    } catch (error) {
      if (mounted) {
        _message('Importazione non riuscita: $error');
      }
    }
  }

  Future<void> _rename(Map<String, Object?> row) async {
    final name = await askText(
      context,
      title: 'Rinomina file',
      initial: row['name'] as String,
    );

    if (!mounted || name == null || name.isEmpty) return;

    await ArchiveDb.instance.renameFile(row['id'] as int, name);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return LabBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: Text(widget.category),
        ),
        body: FutureBuilder<List>>(
          future: _load(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text('Errore: ${snapshot.error}'));
            }

            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }

            final files = snapshot.data!;

            if (files.isEmpty) {
              return const Center(
                child: Text('Nessun file in questa sezione.'),
              );
            }

            return ListView.builder(
              padding: const EdgeInsets.all(14),
              itemCount: files.length,
              itemBuilder: (context, index) {
                final row = files[index];

                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: GlassCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 4,
                    ),
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => FileViewerPage(
                            fileName: row['name'] as String,
                            path: row['path'] as String,
                          ),
                        ),
                      );
                    },
                    child: Row(
                      children: [
                        const AccentIcon(Icons.insert_drive_file_outlined),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            row['name'] as String,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        PopupMenuButton<String>(
                          onSelected: (value) async {
                            if (value == 'rename') {
                              await _rename(row);
                            } else if (value == 'delete') {
                              await ArchiveDb.instance.deleteFile(
                                row['id'] as int,
                                row['path'] as String,
                              );

                              if (mounted) setState(() {});
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'rename',
                              child: Text('Rinomina'),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text('Elimina'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
        floatingActionButton: FloatingActionButton(
          onPressed: _importFile,
          child: const Icon(Icons.add),
        ),
      ),
    );
  }
}

class FileViewerPage extends StatefulWidget {
  const FileViewerPage({
    super.key,
    required this.fileName,
    required this.path,
  });

  final String fileName;
  final String path;

  @override
  State<FileViewerPage> createState() => _FileViewerPageState();
}

class _FileViewerPageState extends State<FileViewerPage> {
  final TextEditingController _controller = TextEditingController();

  bool _loading = true;
  bool _editable = false;
  String? _error;

  String get _extension => p.extension(widget.path).toLowerCase();

  bool get _isImage =>
      ['.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp'].contains(_extension);

  bool get _isPdf => _extension == '.pdf';

  bool get _isMarkdown => ['.md', '.markdown'].contains(_extension);

  @override
  void initState() {
    super.initState();
    _loadTextFile();
  }

  Future<bool> _hasPdfHeader(File file) async {
    final raf = await file.open(mode: FileMode.read);
    try {
      final header = await raf.read(5);
      if (header.length < 5) return false;
      return header[0] == 0x25 &&
          header[1] == 0x50 &&
          header[2] == 0x44 &&
          header[3] == 0x46 &&
          header[4] == 0x2D;
    } finally {
      await raf.close();
    }
  }

  Future<void> _loadTextFile() async {
    if (_isImage) {
      if (mounted) setState(() => _loading = false);
      return;
    }

    try {
      final file = File(widget.path);

      if (!await file.exists()) {
        throw Exception('Il file non esiste più.');
      }

      if (_isPdf) {
        final length = await file.length();
        if (length == 0) {
          throw Exception('Il file PDF è vuoto (0 byte).');
        }
        if (!await _hasPdfHeader(file)) {
          throw Exception(
            'Formato PDF non valido (FPDF_ERR_FORMAT): intestazione %PDF- assente.',
          );
        }
        if (mounted) setState(() => _loading = false);
        return;
      }

      _controller.text = await file.readAsString();
    } catch (error) {
      _error = 'Impossibile leggere il file: $error';
    }

    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save() async {
    try {
      await File(widget.path).writeAsString(_controller.text);

      if (!mounted) return;

      setState(() => _editable = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('File salvato')),
      );
    } catch (error) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Errore durante il salvataggio: $error')),
      );
    }
  }

  Widget _buildPdfError(String message) {
    return GlassCard(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                AccentIcon(Icons.picture_as_pdf_outlined, size: 28),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'PDF non apribile',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(message),
            const SizedBox(height: 8),
            Text(
              widget.path,
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return _isPdf ? _buildPdfError(_error!) : Center(child: Text(_error!));
    }

    if (_isImage) {
      return InteractiveViewer(
        minScale: 0.5,
        maxScale: 5,
        child: Center(
          child: Image.file(
            File(widget.path),
            fit: BoxFit.contain,
            errorBuilder: (context, error, stackTrace) {
              return Text('Impossibile visualizzare l’immagine: $error');
            },
          ),
        ),
      );
    }

    if (_isPdf) {
      return PdfViewer.file(
        widget.path,
        params: PdfViewerParams(
          errorBannerBuilder: (context, error, stackTrace, documentRef) {
            return _buildPdfError('Errore pdfrx: $error');
          },
        ),
      );
    }

    if (_isMarkdown && !_editable) {
      return Markdown(
        data: _controller.text,
        selectable: true,
      );
    }

    return TextField(
      controller: _controller,
      readOnly: !_editable,
      expands: true,
      maxLines: null,
      minLines: null,
      style: TextStyle(
        fontFamily: _isMarkdown ? null : 'monospace',
        fontSize: 14,
      ),
      decoration: const InputDecoration(border: InputBorder.none),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canEdit = !_isImage && !_isPdf;

    return LabBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: Text(widget.fileName),
          actions: [
            if (canEdit && !_loading && _error == null)
              IconButton(
                tooltip: _editable ? 'Salva' : 'Modifica',
                icon: Icon(_editable ? Icons.save_outlined : Icons.edit),
                onPressed: () {
                  if (_editable) {
                    _save();
                  } else {
                    setState(() => _editable = true);
                  }
                },
              ),
          ],
        ),
        body: Padding(
          padding: const EdgeInsets.all(12),
          child: _isPdf || _isImage
              ? _buildContent()
              : GlassCard(child: _buildContent()),
        ),
      ),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _addressController =
      TextEditingController(text: AppSettings.pcAddress);

  bool _sending = false;

  @override
  void dispose() {
    _addressController.dispose();
    super.dispose();
  }

  Future<void> _chooseAccent() async {
    Color selected = accentColor.value;

    final result = await showDialog<Color>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Colore accent'),
          content: SingleChildScrollView(
            child: BlockPicker(
              pickerColor: selected,
              onColorChanged: (color) => selected = color,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annulla'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, selected),
              child: const Text('Applica'),
            ),
          ],
        );
      },
    );

    if (result != null) await AppSettings.setAccent(result);
  }

  Future<void> _sendBackup() async {
    final address = _addressController.text.trim();

    if (address.isEmpty) {
      _showMessage('Inserisci l’indirizzo del ricevitore sul PC.');
      return;
    }

    await AppSettings.setPcAddress(address);
    if (!mounted) return;

    setState(() => _sending = true);

    try {
      final message = await BackupService.createAndSend(address);
      if (mounted) _showMessage(message);
    } catch (error) {
      if (mounted) _showMessage('Backup non riuscito: $error');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LabBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: const Text('Impostazioni'),
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            GlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Aspetto',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Scegli il colore accent per icone, bordi ed effetti.',
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _chooseAccent,
                    icon: const AccentIcon(Icons.palette_outlined),
                    label: const Text('Scegli colore'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const GlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Archiviazione',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'Database e file sono salvati nella cartella privata '
                    'dell’app sul telefono.',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            GlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Backup sul PC',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Collega telefono e PC alla rete dell’ESP32. Inserisci '
                    'l’indirizzo del ricevitore avviato sul PC.',
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _addressController,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'Indirizzo del ricevitore PC',
                      hintText: 'http://192.168.4.2:8765',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _sending ? null : _sendBackup,
                    icon: _sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.upload),
                    label: Text(_sending ? 'Invio…' : 'Invia backup'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
