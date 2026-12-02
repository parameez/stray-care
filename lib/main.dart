import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const baseUrl = 'https://buapi.gamification.in.th';
const teamId = 'team-2569-0005';
const animalsPath = '/api/v1/stray-animals/animals';
const sheltersPath = '/api/v1/stray-animals/shelters';
const reportsPath = '/api/v1/stray-animals/reports';
const adoptionsPath = '/api/v1/stray-animals/adoptions';
const pageSize = 10;
const headers = {'X-Team-ID': teamId, 'Content-Type': 'application/json'};

class F {
  final String key, label;
  final bool required, multi;
  const F(this.key, this.label, {this.required = false, this.multi = false});
}

const reportFields = [
  F('title', 'หัวข้อ / ชนิดสัตว์', required: true),
  F('description', 'ลักษณะและอาการ', multi: true),
  F('location.name', 'สถานที่พบ', required: true),
  F('location.address', 'ที่อยู่เพิ่มเติม'),
  F('contact.name', 'ชื่อผู้แจ้ง'),
  F('contact.email', 'อีเมลติดต่อ'),
];
const adoptionFields = [
  F('title', 'หัวข้อคำขอ', required: true),
  F('description', 'เหตุผล / ที่อยู่อาศัย', multi: true),
  F('contact.name', 'ชื่อผู้ขอรับเลี้ยง', required: true),
  F('contact.email', 'อีเมลติดต่อ', required: true),
];

late SharedPreferences prefs;

// ================= helpers =================
Map asMap(dynamic v) => v is Map ? v : {};

dynamic pick(Map m, List<String> keys) {
  for (final k in keys) {
    if (m[k] != null && '${m[k]}'.isNotEmpty) return m[k];
  }
  return null;
}

String? imgUrl(dynamic u) {
  if (u == null || '$u'.isEmpty) return null;
  final s = '$u';
  return s.startsWith('http') ? s : '$baseUrl${s.startsWith('/') ? '' : '/'}$s';
}

String titleOf(Map m) => '${pick(m, ['title', 'name']) ?? 'ไม่มีชื่อ'}';

String placeOf(Map m) {
  final l = m['location'];
  if (l is Map) return '${pick(l, ['name', 'address']) ?? ''}';
  return l == null ? '' : '$l';
}

String? shelterIdOf(Map m) {
  final v = m['shelter_id'] ?? asMap(m['related'])['shelters_id'];
  return v?.toString();
}

Map<String, dynamic> buildBody(Map<String, String> flat) {
  final out = <String, dynamic>{};
  flat.forEach((k, v) {
    if (v.trim().isEmpty) return;
    final parts = k.split('.');
    var cur = out;
    for (var i = 0; i < parts.length - 1; i++) {
      cur = cur.putIfAbsent(
        parts[i],
        () => <String, dynamic>{},
      ) as Map<String, dynamic>;
    }
    cur[parts.last] = v.trim();
  });
  return out;
}

String errText(int code) {
  switch (code) {
    case 400:
    case 422:
      return 'ข้อมูลไม่ถูกต้องหรือฟิลด์ไม่ตรงกับ API ($code)';
    case 401:
      return 'ไม่มีสิทธิ์เข้าถึง (401)';
    case 403:
      return 'Team ID ยังไม่ได้ลงทะเบียน (403)';
    case 404:
      return 'ไม่พบข้อมูล (404)';
    case 429:
      return 'เรียกบ่อยเกินไป รอสักครู่แล้วลองใหม่ (429)';
    default:
      return code >= 500
          ? 'เซิร์ฟเวอร์ขัดข้อง ($code)'
          : 'เกิดข้อผิดพลาด ($code)';
  }
}

Color statusColor(String? s) {
  final t = (s ?? '').toLowerCase();
  if (t.contains('adopt') ||
      t.contains('done') ||
      t.contains('rescued') ||
      t.contains('available')) {
    return Colors.green;
  }
  if (t.contains('pending') ||
      t.contains('treat') ||
      t.contains('open') ||
      t.contains('received')) {
    return Colors.orange;
  }
  return Colors.blueGrey;
}

// ================= API =================
class PageData {
  final List<Map> items;
  final int? total;
  PageData(this.items, this.total);
}

Future<http.Response> send(Future<http.Response> Function() call) async {
  try {
    return await call().timeout(const Duration(seconds: 20));
  } on TimeoutException {
    throw 'เซิร์ฟเวอร์ตอบช้า ลองใหม่อีกครั้ง';
  } catch (_) {
    throw 'เชื่อมต่ออินเทอร์เน็ตไม่ได้';
  }
}

dynamic decode(http.Response r) {
  try {
    return jsonDecode(utf8.decode(r.bodyBytes));
  } catch (_) {
    throw 'ข้อมูลจากเซิร์ฟเวอร์ผิดรูปแบบ ลองใหม่อีกครั้ง';
  }
}

Future<PageData> fetchPage(String path, Map<String, String> q) async {
  final uri = Uri.parse('$baseUrl$path').replace(queryParameters: q);
  final r = await send(() => http.get(uri, headers: headers));
  if (r.statusCode != 200) throw errText(r.statusCode);
  final body = decode(r);
  List list = [];
  int? total;
  if (body is List) {
    list = body;
  } else if (body is Map) {
    if (body['data'] is List) list = body['data'];
    final t = asMap(body['meta'])['total'];
    total = t is num ? t.toInt() : int.tryParse('$t');
  }
  return PageData(list.whereType<Map>().toList(), total);
}

Future<Map?> fetchOne(String path, String id) async {
  final r = await send(
    () => http.get(Uri.parse('$baseUrl$path/$id'), headers: headers),
  );
  if (r.statusCode != 200) return null;
  final b = decode(r);
  return b is Map ? asMap(b['data'] ?? b) : null;
}

Future<String?> postJson(String path, Map body) async {
  final r = await send(
    () => http.post(
      Uri.parse('$baseUrl$path'),
      headers: headers,
      body: jsonEncode(body),
    ),
  );
  if (r.statusCode < 200 || r.statusCode >= 300) throw errText(r.statusCode);
  try {
    final b = jsonDecode(utf8.decode(r.bodyBytes));
    if (b is Map) return asMap(b['data'] ?? b)['id']?.toString();
  } catch (_) {}
  return null;
}

// ================= รายการโปรด (บันทึกลงเครื่อง) =================
final favorites = ValueNotifier<Map<String, Map>>({});
String keyOf(Map m) => '${m['id'] ?? m['title']}';

void loadFavs() {
  try {
    final raw = prefs.getString('favs');
    if (raw != null) {
      final d = jsonDecode(raw) as Map;
      favorites.value = d.map((k, v) => MapEntry('$k', asMap(v)));
    }
  } catch (_) {}
}

void toggleFav(Map m) {
  final f = Map<String, Map>.from(favorites.value);
  final k = keyOf(m);
  f.containsKey(k) ? f.remove(k) : f[k] = m;
  favorites.value = f;
  prefs.setString('favs', jsonEncode(f));
}

// ================= app =================
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  prefs = await SharedPreferences.getInstance();
  loadFavs();
  runApp(const StrayCareApp());
}

class StrayCareApp extends StatelessWidget {
  const StrayCareApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'STRAY CARE',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.orange),
    home: const RootPage(),
  );
}

class RootPage extends StatefulWidget {
  const RootPage({super.key});
  @override
  State<RootPage> createState() => _RootPageState();
}

class _RootPageState extends State<RootPage> {
  int tab = 0;
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: tab,
        children: const [
          ListPage(
            path: animalsPath,
            title: '🐾 สัตว์ในความดูแล',
            kind: 'animal',
          ),
          ListPage(
            path: sheltersPath,
            title: '🏠 ศูนย์พักพิง',
            kind: 'shelter',
          ),
          ListPage(path: reportsPath, title: '📣 รายงานปัญหา', kind: 'report'),
          FavPage(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.pets), label: 'สัตว์'),
          NavigationDestination(
            icon: Icon(Icons.home_work),
            label: 'ศูนย์พักพิง',
          ),
          NavigationDestination(icon: Icon(Icons.campaign), label: 'รายงาน'),
          NavigationDestination(icon: Icon(Icons.favorite), label: 'โปรด'),
        ],
      ),
    );
  }
}

// ================= widgets กลาง =================
class ErrorBox extends StatelessWidget {
  final String msg;
  final VoidCallback onRetry;
  const ErrorBox({super.key, required this.msg, required this.onRetry});
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_off, size: 48, color: Colors.grey),
          const SizedBox(height: 8),
          Text(msg, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: const Text('ลองใหม่'),
          ),
        ],
      ),
    ),
  );
}

class Thumb extends StatelessWidget {
  final dynamic url;
  final double size;
  final IconData icon;
  const Thumb({
    super.key,
    required this.url,
    this.size = 90,
    this.icon = Icons.pets,
  });
  @override
  Widget build(BuildContext context) {
    final u = imgUrl(url);
    return SizedBox(
      width: size,
      height: size,
      child: u == null
          ? Container(
              color: Colors.orange.shade100,
              child: Icon(icon, color: Colors.orange),
            )
          : Image.network(
              u,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                color: Colors.grey.shade200,
                child: const Icon(Icons.broken_image, color: Colors.grey),
              ),
            ),
    );
  }
}

class FavButton extends StatelessWidget {
  final Map item;
  const FavButton({super.key, required this.item});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: favorites,
    builder: (_, f, _) => IconButton(
      icon: Icon(
        f.containsKey(keyOf(item)) ? Icons.favorite : Icons.favorite_border,
        color: Colors.red,
      ),
      onPressed: () => toggleFav(item),
    ),
  );
}

// ================= หน้ารายการ (ใช้ซ้ำ 3 ชุดข้อมูล) =================
class ListPage extends StatefulWidget {
  final String path, title, kind;
  const ListPage({
    super.key,
    required this.path,
    required this.title,
    required this.kind,
  });
  @override
  State<ListPage> createState() => _ListPageState();
}

class _ListPageState extends State<ListPage> {
  List<Map> items = [];
  bool loading = true, hasNext = false;
  String? error;
  int page = 1;
  String search = '';
  final ctrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final q = {'page': '$page', 'limit': '$pageSize'};
      if (search.isNotEmpty) q['search'] = search;
      final d = await fetchPage(widget.path, q);
      items = d.items;
      hasNext = d.total != null
          ? page * pageSize < d.total!
          : items.length >= pageSize;
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => loading = false);
  }

  void reset() {
    search = '';
    page = 1;
    ctrl.clear();
    load();
  }

  Future<void> newReport() async {
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => FormPage(
          title: 'แจ้งรายงานปัญหา',
          path: reportsPath,
          fields: reportFields,
          draftKey: 'draft_report',
          extra: {
            'urgency': 'normal',
            'reported_at': DateTime.now().toUtc().toIso8601String(),
          },
        ),
      ),
    );
    if (ok == true) reset();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [IconButton(onPressed: load, icon: const Icon(Icons.refresh))],
      ),
      floatingActionButton: widget.kind == 'report'
          ? FloatingActionButton.extended(
              onPressed: newReport,
              icon: const Icon(Icons.add_a_photo),
              label: const Text('แจ้งปัญหา'),
            )
          : null,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: SearchBar(
              controller: ctrl,
              hintText: 'ค้นหา',
              leading: const Icon(Icons.search),
              trailing: [
                if (search.isNotEmpty)
                  IconButton(icon: const Icon(Icons.close), onPressed: reset),
              ],
              onSubmitted: (v) {
                search = v.trim();
                page = 1;
                load();
              },
            ),
          ),
          Expanded(child: _body()),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: page > 1 && !loading
                        ? () {
                            page--;
                            load();
                          }
                        : null,
                    icon: const Icon(Icons.chevron_left),
                    label: const Text('ก่อนหน้า'),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      'หน้า $page',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: hasNext && !loading
                        ? () {
                            page++;
                            load();
                          }
                        : null,
                    icon: const Icon(Icons.chevron_right),
                    label: const Text('ถัดไป'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (loading) return const Center(child: CircularProgressIndicator());
    if (error != null) return ErrorBox(msg: error!, onRetry: load);
    if (items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.search_off, size: 48, color: Colors.grey),
            const SizedBox(height: 8),
            const Text('ไม่พบข้อมูลตามเงื่อนไขนี้'),
            const SizedBox(height: 8),
            FilledButton(onPressed: reset, child: const Text('ล้างการค้นหา')),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: load,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        itemCount: items.length,
        itemBuilder: (_, i) => ItemCard(item: items[i], kind: widget.kind),
      ),
    );
  }
}

class ItemCard extends StatelessWidget {
  final Map item;
  final String kind;
  const ItemCard({super.key, required this.item, required this.kind});
  @override
  Widget build(BuildContext context) {
    final status = item['status']?.toString();
    final place = placeOf(item);
    final icon = kind == 'shelter'
        ? Icons.home_work
        : (kind == 'report' ? Icons.campaign : Icons.pets);
    return Card(
      margin: const EdgeInsets.only(top: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => DetailPage(item: item, kind: kind),
          ),
        ),
        child: Row(
          children: [
            Thumb(url: item['image_url'], icon: icon),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      titleOf(item),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (place.isNotEmpty)
                      Text(
                        place,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.grey.shade700,
                          fontSize: 13,
                        ),
                      ),
                    if (status != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          status,
                          style: TextStyle(
                            fontSize: 12,
                            color: statusColor(status),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (kind == 'animal') FavButton(item: item),
          ],
        ),
      ),
    );
  }
}

// ================= รายละเอียด (เชื่อมสัตว์ ↔ ศูนย์พักพิง) =================
class DetailPage extends StatefulWidget {
  final Map item;
  final String kind;
  const DetailPage({super.key, required this.item, required this.kind});
  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  Map? shelter;
  bool shelterLoading = false;

  @override
  void initState() {
    super.initState();
    final sid = shelterIdOf(widget.item);
    if (widget.kind == 'animal' && sid != null && sid.isNotEmpty) {
      shelterLoading = true;
      fetchOne(sheltersPath, sid)
          .then((s) {
            if (mounted) {
              setState(() {
                shelter = s;
                shelterLoading = false;
              });
            }
          })
          .catchError((_) {
            if (mounted) setState(() => shelterLoading = false);
          });
    }
  }

  Widget row(String label, dynamic v) {
    if (v == null || '$v'.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(label, style: TextStyle(color: Colors.grey.shade600)),
          ),
          Expanded(child: SelectableText('$v')),
        ],
      ),
    );
  }

  void openForm(
    String title,
    String path,
    List<F> fields,
    String draft,
    Map<String, dynamic> extra,
  ) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FormPage(
          title: title,
          path: path,
          fields: fields,
          draftKey: draft,
          extra: extra,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final con = asMap(it['contact']);
    final credit = it['image_credit'];
    final isAnimal = widget.kind == 'animal';
    return Scaffold(
      appBar: AppBar(
        title: Text(titleOf(it)),
        actions: [if (isAnimal) FavButton(item: it)],
      ),
      bottomNavigationBar: isAnimal
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.campaign),
                        label: const Text('แจ้งปัญหาตัวนี้'),
                        onPressed: () => openForm(
                          'แจ้งปัญหา: ${titleOf(it)}',
                          reportsPath,
                          reportFields,
                          'draft_report_${keyOf(it)}',
                          {
                            'animal_id': it['id'],
                            'urgency': 'normal',
                            'reported_at': DateTime.now()
                                .toUtc()
                                .toIso8601String(),
                          },
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        icon: const Icon(Icons.favorite),
                        label: const Text('ขอรับเลี้ยง'),
                        onPressed: () => openForm(
                          'ขอรับเลี้ยง: ${titleOf(it)}',
                          adoptionsPath,
                          adoptionFields,
                          'draft_adopt_${keyOf(it)}',
                          {
                            'animal_id': it['id'],
                            if (shelterIdOf(it) != null)
                              'shelter_id': shelterIdOf(it),
                            'requirements': ['ยินยอมติดตามหลังรับเลี้ยง'],
                            'adoption_fee_thb': 0,
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          : null,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              height: 220,
              width: double.infinity,
              child: FittedBox(
                fit: BoxFit.cover,
                clipBehavior: Clip.hardEdge,
                child: Thumb(url: it['image_url'], size: 220),
              ),
            ),
          ),
          if (credit != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'ภาพ: $credit',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ),
          const SizedBox(height: 12),
          Text(
            titleOf(it),
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
          ),
          if (it['status'] != null)
            Text(
              '${it['status']}',
              style: TextStyle(
                color: statusColor('${it['status']}'),
                fontWeight: FontWeight.w600,
              ),
            ),
          const SizedBox(height: 8),
          row('รายละเอียด', it['description']),
          row('สถานที่', placeOf(it)),
          row('ที่อยู่', asMap(it['location'])['address']),
          row('ความเร่งด่วน', it['urgency']),
          row('ผู้ติดต่อ', con['name']),
          row('อีเมล', con['email']),
          if (shelterLoading)
            const Padding(
              padding: EdgeInsets.all(12),
              child: LinearProgressIndicator(),
            ),
          if (shelter != null)
            Card(
              margin: const EdgeInsets.only(top: 12),
              child: ListTile(
                leading: const Icon(Icons.home_work),
                title: Text('อยู่ที่: ${titleOf(shelter!)}'),
                subtitle: Text(placeOf(shelter!)),
              ),
            ),
        ],
      ),
    );
  }
}

// ================= ฟอร์มเขียนข้อมูล (ใช้ซ้ำ 2 ฟีเจอร์) =================
class FormPage extends StatefulWidget {
  final String title, path, draftKey;
  final List<F> fields;
  final Map<String, dynamic> extra;
  const FormPage({
    super.key,
    required this.title,
    required this.path,
    required this.fields,
    required this.draftKey,
    required this.extra,
  });
  @override
  State<FormPage> createState() => _FormPageState();
}

class _FormPageState extends State<FormPage> {
  final ctrls = <String, TextEditingController>{};
  final formKey = GlobalKey<FormState>();
  bool sending = false;
  String? error;

  @override
  void initState() {
    super.initState();
    Map draft = {};
    try {
      draft = asMap(jsonDecode(prefs.getString(widget.draftKey) ?? '{}'));
    } catch (_) {}
    for (final f in widget.fields) {
      final c = TextEditingController(text: '${draft[f.key] ?? ''}');
      c.addListener(saveDraft);
      ctrls[f.key] = c;
    }
  }

  void saveDraft() {
    prefs.setString(
      widget.draftKey,
      jsonEncode({for (final e in ctrls.entries) e.key: e.value.text}),
    );
  }

  @override
  void dispose() {
    for (final c in ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> submit() async {
    if (sending || !formKey.currentState!.validate()) return;
    setState(() {
      sending = true;
      error = null;
    });
    try {
      final body = buildBody({
        for (final e in ctrls.entries) e.key: e.value.text,
      });
      body.addAll(widget.extra);
      final id = await postJson(widget.path, body);
      if (id == null) {
        throw 'บันทึกแล้วแต่ไม่ได้รับ id กลับมา ตรวจรายการอีกครั้ง';
      }
      final saved = await fetchOne(widget.path, id);
      if (saved == null) throw 'ส่งแล้วแต่อ่านกลับมาตรวจไม่พบ ข้อมูลที่กรอกยังอยู่ ลองส่งอีกครั้ง';
      await prefs.remove(widget.draftKey);
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('บันทึกสำเร็จ ✅'),
          content: Text(
            'ตรวจจากเซิร์ฟเวอร์แล้ว\n'
            'รหัส: ${saved['id']}\n'
            'หัวข้อ: ${saved['title']}\n'
            'สถานะ: ${saved['status'] ?? '-'}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('ตกลง'),
            ),
          ],
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
    if (mounted) setState(() => sending = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Form(
        key: formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            for (final f in widget.fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TextFormField(
                  controller: ctrls[f.key],
                  maxLines: f.multi ? 4 : 1,
                  decoration: InputDecoration(
                    labelText: f.required ? '${f.label} *' : f.label,
                    border: const OutlineInputBorder(),
                  ),
                  validator: (v) =>
                      f.required && (v == null || v.trim().isEmpty)
                      ? 'กรุณากรอก'
                      : null,
                ),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(error!, style: const TextStyle(color: Colors.red)),
              ),
            FilledButton.icon(
              onPressed: sending ? null : submit,
              icon: sending
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send),
              label: Text(
                sending
                    ? 'กำลังส่ง...'
                    : (error != null ? 'ส่งอีกครั้ง' : 'ส่งข้อมูล'),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'ข้อมูลที่กรอกจะถูกเก็บไว้ในเครื่อง แม้ปิดแอปก่อนส่ง',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }
}

// ================= รายการโปรด =================
class FavPage extends StatelessWidget {
  const FavPage({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('❤️ รายการโปรด')),
      body: ValueListenableBuilder(
        valueListenable: favorites,
        builder: (_, f, _) {
          if (f.isEmpty) {
            return const Center(
              child: Text(
                'ยังไม่มีรายการโปรด\nกดรูปหัวใจที่การ์ดสัตว์เพื่อบันทึก',
                textAlign: TextAlign.center,
              ),
            );
          }
          final list = f.values.toList();
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            itemCount: list.length,
            itemBuilder: (_, i) => ItemCard(item: list[i], kind: 'animal'),
          );
        },
      ),
    );
  }
}
