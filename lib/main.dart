import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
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

final emailRegex = RegExp(r'^[\w.+\-]+@[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)+$');

Map asMap(dynamic v) => v is Map ? v : {};

dynamic pick(Map m, List<String> keys) {
  for (final k in keys) {
    if (m[k] != null && '${m[k]}'.isNotEmpty) return m[k];
  }
  return null;
}

dynamic flatGet(Map m, String key) {
  dynamic cur = m;
  for (final p in key.split('.')) {
    if (cur is Map) {
      cur = cur[p];
    } else {
      return null;
    }
  }
  return cur;
}

String? imgUrl(dynamic u) {
  if (u == null || '$u'.isEmpty) return null;
  final s = '$u';
  if (s.startsWith('data:')) return s;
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
    case 413:
      return 'ข้อมูลใหญ่เกินไป อาจเพราะรูป (413)';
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

Future<void> putJson(String path, String id, Map body) async {
  final r = await send(
    () => http.put(
      Uri.parse('$baseUrl$path/$id'),
      headers: headers,
      body: jsonEncode(body),
    ),
  );
  if (r.statusCode < 200 || r.statusCode >= 300) throw errText(r.statusCode);
}

Future<void> deleteOne(String path, String id) async {
  final r = await send(
    () => http.delete(Uri.parse('$baseUrl$path/$id'), headers: headers),
  );
  if (r.statusCode < 200 || r.statusCode >= 300) throw errText(r.statusCode);
}

final favorites = ValueNotifier<Map<String, Map>>({});
final darkMode = ValueNotifier<bool>(false);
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

void toggleDark() {
  darkMode.value = !darkMode.value;
  prefs.setBool('dark', darkMode.value);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  prefs = await SharedPreferences.getInstance();
  darkMode.value = prefs.getBool('dark') ?? false;
  loadFavs();
  runApp(const StrayCareApp());
}

class StrayCareApp extends StatelessWidget {
  const StrayCareApp({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: darkMode,
    builder: (_, dark, _) => MaterialApp(
      title: 'STRAY CARE',
      debugShowCheckedModeBanner: false,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.orange),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: Colors.orange,
        brightness: Brightness.dark,
      ),
      home: const AuthGate(),
    ),
  );
}

// ระบบ Login ทดลอง เก็บข้อมูลผู้ใช้ใน SharedPreferences (ไม่ใช่ระบบปลอดภัยสำหรับใช้งานจริง)
const usersKey = 'demo_users';
const loginKey = 'demo_logged_in';
const currentUserKey = 'demo_current_user';

Future<void> logout(BuildContext context) async {
  await prefs.setBool(loginKey, false);
  await prefs.remove(currentUserKey);
  if (context.mounted) {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const AuthGate()),
      (route) => false,
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  bool checking = true;
  bool loggedIn = false;

  @override
  void initState() {
    super.initState();
    loggedIn = prefs.getBool(loginKey) ?? false;
    checking = false;
  }

  @override
  Widget build(BuildContext context) {
    if (checking) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return loggedIn ? const RootPage() : const LoginPage();
  }
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final formKey = GlobalKey<FormState>();
  final emailCtrl = TextEditingController();
  final passwordCtrl = TextEditingController();
  bool loading = false;
  bool hidePassword = true;
  String? error;

  Map<String, String> get users {
    try {
      final raw = prefs.getString(usersKey);
      if (raw == null) return {};
      final decoded = jsonDecode(raw) as Map;
      return decoded.map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {
      return {};
    }
  }

  Future<void> login() async {
    if (!formKey.currentState!.validate() || loading) return;
    setState(() {
      loading = true;
      error = null;
    });

    final email = emailCtrl.text.trim().toLowerCase();
    final password = passwordCtrl.text;
    if (users[email] == password) {
      await prefs.setBool(loginKey, true);
      await prefs.setString(currentUserKey, email);
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const RootPage()),
          (route) => false,
        );
      }
    } else {
      setState(
        () => error = 'อีเมลหรือรหัสผ่านไม่ถูกต้อง หรือยังไม่ได้สมัครสมาชิก',
      );
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> openRegister() async {
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const RegisterPage()),
    );
    if (result == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('สมัครสมาชิกสำเร็จ กรุณาเข้าสู่ระบบ')),
      );
    }
  }

  @override
  void dispose() {
    emailCtrl.dispose();
    passwordCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.pets, size: 76, color: Colors.orange),
                  const SizedBox(height: 8),
                  const Text(
                    'STRAY CARE',
                    style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
                  ),
                  const Text('เข้าสู่ระบบเพื่อใช้งาน'),
                  const SizedBox(height: 28),
                  TextFormField(
                    controller: emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'อีเมล',
                      prefixIcon: Icon(Icons.email),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) {
                      if ((v ?? '').trim().isEmpty) return 'กรุณากรอกอีเมล';
                      if (!emailRegex.hasMatch(v!.trim())) {
                        return 'รูปแบบอีเมลไม่ถูกต้อง';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: passwordCtrl,
                    obscureText: hidePassword,
                    decoration: InputDecoration(
                      labelText: 'รหัสผ่าน',
                      prefixIcon: const Icon(Icons.lock),
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(
                          hidePassword
                              ? Icons.visibility
                              : Icons.visibility_off,
                        ),
                        onPressed: () =>
                            setState(() => hidePassword = !hidePassword),
                      ),
                    ),
                    validator: (v) =>
                        (v ?? '').isEmpty ? 'กรุณากรอกรหัสผ่าน' : null,
                    onFieldSubmitted: (_) => login(),
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        error!,
                        style: const TextStyle(color: Colors.red),
                      ),
                    ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: loading ? null : login,
                      child: Text(
                        loading ? 'กำลังเข้าสู่ระบบ...' : 'เข้าสู่ระบบ',
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: loading ? null : openRegister,
                    child: const Text('ยังไม่มีบัญชี? สมัครสมาชิก'),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'โหมดทดลอง: ข้อมูลบัญชีเก็บไว้ในเครื่องนี้',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RegisterPage extends StatefulWidget {
  const RegisterPage({super.key});

  @override
  State<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends State<RegisterPage> {
  final formKey = GlobalKey<FormState>();
  final emailCtrl = TextEditingController();
  final passwordCtrl = TextEditingController();
  final confirmCtrl = TextEditingController();
  bool hidePassword = true;
  bool saving = false;
  String? error;

  Future<void> register() async {
    if (!formKey.currentState!.validate() || saving) return;
    setState(() {
      saving = true;
      error = null;
    });

    final email = emailCtrl.text.trim().toLowerCase();
    Map<String, String> users = {};
    try {
      final raw = prefs.getString(usersKey);
      if (raw != null) {
        final decoded = jsonDecode(raw) as Map;
        users = decoded.map((k, v) => MapEntry('$k', '$v'));
      }
    } catch (_) {}

    if (users.containsKey(email)) {
      setState(() {
        error = 'อีเมลนี้สมัครสมาชิกแล้ว';
        saving = false;
      });
      return;
    }

    users[email] = passwordCtrl.text;
    await prefs.setString(usersKey, jsonEncode(users));

    if (mounted) {
      setState(() => saving = false);
      Navigator.pop(context, true);
    }
  }

  @override
  void dispose() {
    emailCtrl.dispose();
    passwordCtrl.dispose();
    confirmCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('สมัครสมาชิก')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'อีเมล',
                      prefixIcon: Icon(Icons.email),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) {
                      if ((v ?? '').trim().isEmpty) return 'กรุณากรอกอีเมล';
                      if (!emailRegex.hasMatch(v!.trim())) {
                        return 'รูปแบบอีเมลไม่ถูกต้อง';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: passwordCtrl,
                    obscureText: hidePassword,
                    decoration: InputDecoration(
                      labelText: 'รหัสผ่าน (อย่างน้อย 6 ตัว)',
                      prefixIcon: const Icon(Icons.lock),
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(
                          hidePassword
                              ? Icons.visibility
                              : Icons.visibility_off,
                        ),
                        onPressed: () =>
                            setState(() => hidePassword = !hidePassword),
                      ),
                    ),
                    validator: (v) {
                      if ((v ?? '').length < 6) {
                        return 'รหัสผ่านต้องมีอย่างน้อย 6 ตัว';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: confirmCtrl,
                    obscureText: hidePassword,
                    decoration: const InputDecoration(
                      labelText: 'ยืนยันรหัสผ่าน',
                      prefixIcon: Icon(Icons.lock_outline),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) {
                      if (v != passwordCtrl.text) return 'รหัสผ่านไม่ตรงกัน';
                      return null;
                    },
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        error!,
                        style: const TextStyle(color: Colors.red),
                      ),
                    ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: saving ? null : register,
                      child: Text(saving ? 'กำลังสมัคร...' : 'สมัครสมาชิก'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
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
          ListPage(
            path: adoptionsPath,
            title: '📝 ประวัติคำขอรับเลี้ยง',
            kind: 'adoption',
          ),
          FavPage(),
          OwnedAdoptionsPage(),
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
          NavigationDestination(icon: Icon(Icons.assignment), label: 'คำขอ'),
          NavigationDestination(icon: Icon(Icons.favorite), label: 'โปรด'),
          NavigationDestination(
            icon: Icon(Icons.pets),
            label: 'สัตว์ที่รับเลี้ยง',
          ),
        ],
      ),
    );
  }
}

// บันทึกข้อมูลสัตว์ที่ผู้ใช้รับเลี้ยงไว้ในเครื่อง แยกข้อมูลตามบัญชีที่ Login
String ownedPetsKey() {
  final email = prefs.getString(currentUserKey) ?? 'guest';
  return 'owned_pets_$email';
}

class OwnedAdoptionsPage extends StatefulWidget {
  const OwnedAdoptionsPage({super.key});

  @override
  State<OwnedAdoptionsPage> createState() => _OwnedAdoptionsPageState();
}

class _OwnedAdoptionsPageState extends State<OwnedAdoptionsPage> {
  List<Map<String, dynamic>> pets = [];
  bool loadingRequests = false;
  String? requestError;

  @override
  void initState() {
    super.initState();
    loadPets();
  }

  // แสดงเฉพาะคำขอที่ได้รับอนุมัติ/รับเลี้ยงสำเร็จ ไม่เอาคำขอที่ยังรอ
  bool adoptionApproved(dynamic status) {
    final value = (status ?? '').toString().toLowerCase().trim();
    return value.contains('approved') ||
        value.contains('accepted') ||
        value.contains('adopted') ||
        value.contains('completed') ||
        value.contains('complete') ||
        value.contains('success') ||
        value == 'done' ||
        value.contains('อนุมัติ') ||
        value.contains('สำเร็จ') ||
        value.contains('รับเลี้ยงแล้ว');
  }

  Future<void> loadPets() async {
    // ข้อมูลที่ผู้ใช้เพิ่ม/แก้ไขเองยังเก็บในเครื่องเหมือนเดิม
    try {
      final raw = prefs.getString(ownedPetsKey());
      if (raw == null) {
        pets = [];
      } else {
        final decoded = jsonDecode(raw) as List;
        pets = decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (_) {
      pets = [];
    }
    if (mounted) setState(() => loadingRequests = true);

    try {
      final email = (prefs.getString(currentUserKey) ?? '')
          .toLowerCase()
          .trim();
      if (email.isNotEmpty) {
        final data = await fetchPage(adoptionsPath, {
          'page': '1',
          'limit': '100',
        });
        final requests = data.items.where((request) {
          final contactEmail =
              '${asMap(request['contact'])['email'] ?? request['contact_email'] ?? ''}'
                  .toLowerCase()
                  .trim();
          return contactEmail == email && adoptionApproved(request['status']);
        }).toList();

        final autoPets = <Map<String, dynamic>>[];
        for (final request in requests) {
          final animalId =
              request['animal_id'] ??
              asMap(request['related'])['animals_id'] ??
              asMap(request['animal'])['id'];
          Map animal = {};
          if (animalId != null) {
            animal = asMap(await fetchOne(animalsPath, '$animalId'));
          }
          final petName = titleOf(animal.isNotEmpty ? animal : request);
          final type =
              pick(animal, ['species', 'type', 'breed']) ??
              pick(request, ['species', 'type', 'breed']) ??
              '-';
          final date =
              pick(request, [
                'adopted_at',
                'approved_at',
                'updated_at',
                'created_at',
              ]) ??
              DateTime.now().toIso8601String().split('T').first;
          final details =
              pick(animal, ['description', 'details', 'health']) ??
              pick(request, ['description', 'notes']) ??
              'รับเลี้ยงจากคำขอที่ได้รับอนุมัติ';
          autoPets.add({
            'id': 'request_${request['id'] ?? animalId ?? petName}',
            'name': petName,
            'type': '$type',
            'date': '$date',
            'details': '$details',
            'automatic': true,
            'image_url': animal['image_url'] ?? request['image_url'],
          });
        }

        // คำขอจาก API นำหน้า และกันรายการซ้ำตามรหัสคำขอ
        final manualPets = pets
            .where((pet) => pet['automatic'] != true)
            .toList();
        pets = [...autoPets, ...manualPets];
      }
    } catch (e) {
      requestError = '$e';
    }
    if (mounted) setState(() => loadingRequests = false);
  }

  Future<void> savePets() async {
    await prefs.setString(ownedPetsKey(), jsonEncode(pets));
  }

  Future<void> addOrEditPet([Map<String, dynamic>? pet]) async {
    final result = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(builder: (_) => OwnedPetFormPage(pet: pet)),
    );
    if (result == null) return;

    setState(() {
      if (pet == null) {
        result['id'] = DateTime.now().microsecondsSinceEpoch.toString();
        pets.insert(0, result);
      } else {
        final index = pets.indexWhere((e) => e['id'] == pet['id']);
        if (index != -1) pets[index] = result..['id'] = pet['id'];
      }
    });
    await savePets();
  }

  Future<void> deletePet(Map<String, dynamic> pet) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('ลบข้อมูลสัตว์ตัวนี้?'),
        content: Text('ต้องการลบ "${pet['name']}" ใช่ไหม'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('ลบ'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    setState(() => pets.removeWhere((e) => e['id'] == pet['id']));
    await savePets();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('🐾 สัตว์ที่รับเลี้ยง'),
        actions: [
          IconButton(
            tooltip: 'โหลดข้อมูลคำขอที่อนุมัติแล้ว',
            icon: const Icon(Icons.refresh),
            onPressed: loadPets,
          ),
          const DarkButton(),
          IconButton(
            tooltip: 'ออกจากระบบ',
            icon: const Icon(Icons.logout),
            onPressed: () => logout(context),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: addOrEditPet,
        icon: const Icon(Icons.add),
        label: const Text('เพิ่มสัตว์ที่รับเลี้ยง'),
      ),
      body: pets.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'ยังไม่มีข้อมูลสัตว์ที่รับเลี้ยง\nกดปุ่ม + เพื่อเพิ่มข้อมูล',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 90),
              itemCount: pets.length,
              itemBuilder: (_, index) {
                final pet = pets[index];
                return Card(
                  child: ListTile(
                    leading: pet['image_url'] != null
                        ? ClipOval(
                            child: Thumb(url: pet['image_url'], size: 48),
                          )
                        : const CircleAvatar(
                            backgroundColor: Colors.orange,
                            child: Icon(Icons.pets, color: Colors.white),
                          ),
                    title: Text(
                      '${pet['name'] ?? 'ไม่มีชื่อ'}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      'ชนิด: ${pet['type'] ?? '-'}\n'
                      'วันที่รับเลี้ยง: ${pet['date'] ?? '-'}\n'
                      '${pet['details'] ?? ''}',
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                    ),
                    isThreeLine: true,
                    onTap: pet['automatic'] == true
                        ? null
                        : () => addOrEditPet(pet),
                    trailing: pet['automatic'] == true
                        ? const Chip(label: Text('อนุมัติแล้ว'))
                        : PopupMenuButton<String>(
                            onSelected: (v) {
                              if (v == 'edit') addOrEditPet(pet);
                              if (v == 'delete') deletePet(pet);
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: 'edit',
                                child: Text('แก้ไขข้อมูล'),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Text('ลบข้อมูล'),
                              ),
                            ],
                          ),
                  ),
                );
              },
            ),
    );
  }
}

class OwnedPetFormPage extends StatefulWidget {
  final Map<String, dynamic>? pet;
  const OwnedPetFormPage({super.key, this.pet});

  @override
  State<OwnedPetFormPage> createState() => _OwnedPetFormPageState();
}

class _OwnedPetFormPageState extends State<OwnedPetFormPage> {
  final formKey = GlobalKey<FormState>();
  late final TextEditingController nameCtrl;
  late final TextEditingController typeCtrl;
  late final TextEditingController dateCtrl;
  late final TextEditingController detailsCtrl;

  @override
  void initState() {
    super.initState();
    final pet = widget.pet ?? {};
    nameCtrl = TextEditingController(text: '${pet['name'] ?? ''}');
    typeCtrl = TextEditingController(text: '${pet['type'] ?? ''}');
    dateCtrl = TextEditingController(text: '${pet['date'] ?? ''}');
    detailsCtrl = TextEditingController(text: '${pet['details'] ?? ''}');
  }

  @override
  void dispose() {
    nameCtrl.dispose();
    typeCtrl.dispose();
    dateCtrl.dispose();
    detailsCtrl.dispose();
    super.dispose();
  }

  void save() {
    if (!formKey.currentState!.validate()) return;
    Navigator.pop(context, <String, dynamic>{
      'id': widget.pet?['id'],
      'name': nameCtrl.text.trim(),
      'type': typeCtrl.text.trim(),
      'date': dateCtrl.text.trim(),
      'details': detailsCtrl.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.pet != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(editing ? 'แก้ไขข้อมูลสัตว์' : 'เพิ่มสัตว์ที่รับเลี้ยง'),
      ),
      body: Form(
        key: formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: nameCtrl,
              decoration: const InputDecoration(
                labelText: 'ชื่อสัตว์ *',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.pets),
              ),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'กรุณากรอกชื่อสัตว์' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: typeCtrl,
              decoration: const InputDecoration(
                labelText: 'ชนิด / สายพันธุ์',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: dateCtrl,
              decoration: const InputDecoration(
                labelText: 'วันที่รับเลี้ยง (เช่น 04/12/2026)',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.calendar_month),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: detailsCtrl,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: 'รายละเอียด (อายุ, สี, สุขภาพ, หมายเหตุ)',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: save,
              icon: const Icon(Icons.save),
              label: Text(editing ? 'บันทึกการแก้ไข' : 'บันทึกข้อมูล'),
            ),
          ],
        ),
      ),
    );
  }
}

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
    final broken = Container(
      color: Colors.grey.shade200,
      child: const Icon(Icons.broken_image, color: Colors.grey),
    );
    Widget child;
    if (u == null) {
      child = Container(
        color: Colors.orange.shade100,
        child: Icon(icon, color: Colors.orange),
      );
    } else if (u.startsWith('data:')) {
      try {
        final Uint8List bytes = base64Decode(u.substring(u.indexOf(',') + 1));
        child = Image.memory(
          bytes,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => broken,
        );
      } catch (_) {
        child = broken;
      }
    } else {
      child = Image.network(
        u,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => broken,
      );
    }
    return SizedBox(width: size, height: size, child: child);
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

class DarkButton extends StatelessWidget {
  const DarkButton({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: darkMode,
    builder: (_, d, _) => IconButton(
      onPressed: toggleDark,
      tooltip: 'โหมดมืด',
      icon: Icon(d ? Icons.light_mode : Icons.dark_mode),
    ),
  );
}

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
  String? statusFilter;
  String sortMode = 'default';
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
      if (statusFilter != null && !statuses.contains(statusFilter)) {
        statusFilter = null;
      }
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

  List<String> get statuses {
    final s = <String>{};
    for (final m in items) {
      final v = m['status']?.toString();
      if (v != null && v.isNotEmpty) s.add(v);
    }
    return s.toList()..sort();
  }

  List<Map> get visible {
    final list = items.where((m) {
      return statusFilter == null || m['status']?.toString() == statusFilter;
    }).toList();
    switch (sortMode) {
      case 'name_asc':
        list.sort((a, b) => titleOf(a).compareTo(titleOf(b)));
        break;
      case 'name_desc':
        list.sort((a, b) => titleOf(b).compareTo(titleOf(a)));
        break;
      case 'status':
        list.sort(
          (a, b) => '${a['status'] ?? ''}'.compareTo('${b['status'] ?? ''}'),
        );
        break;
    }
    return list;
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
          allowImage: true,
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
        actions: [
          IconButton(
            tooltip: 'ออกจากระบบ',
            icon: const Icon(Icons.logout),
            onPressed: () => logout(context),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.sort),
            tooltip: 'เรียงลำดับ',
            initialValue: sortMode,
            onSelected: (v) => setState(() => sortMode = v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'default', child: Text('ตามเซิร์ฟเวอร์')),
              PopupMenuItem(value: 'name_asc', child: Text('ชื่อ ก-ฮ / A-Z')),
              PopupMenuItem(value: 'name_desc', child: Text('ชื่อ ฮ-ก / Z-A')),
              PopupMenuItem(value: 'status', child: Text('ตามสถานะ')),
            ],
          ),
          const DarkButton(),
          IconButton(onPressed: load, icon: const Icon(Icons.refresh)),
        ],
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
          if (statuses.isNotEmpty)
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: const Text('ทั้งหมด'),
                      selected: statusFilter == null,
                      onSelected: (_) => setState(() => statusFilter = null),
                    ),
                  ),
                  for (final s in statuses)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(s),
                        selected: statusFilter == s,
                        onSelected: (_) => setState(
                          () => statusFilter = statusFilter == s ? null : s,
                        ),
                      ),
                    ),
                ],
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
    final list = visible;
    if (list.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.search_off, size: 48, color: Colors.grey),
            const SizedBox(height: 8),
            const Text('ไม่พบข้อมูลตามเงื่อนไขนี้'),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: () {
                statusFilter = null;
                reset();
              },
              child: const Text('ล้างการค้นหา'),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: load,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        itemCount: list.length,
        itemBuilder: (_, i) =>
            ItemCard(item: list[i], kind: widget.kind, onChanged: load),
      ),
    );
  }
}

class ItemCard extends StatelessWidget {
  final Map item;
  final String kind;
  final VoidCallback? onChanged;
  const ItemCard({
    super.key,
    required this.item,
    required this.kind,
    this.onChanged,
  });
  @override
  Widget build(BuildContext context) {
    final status = item['status']?.toString();
    final place = placeOf(item);
    final icon = kind == 'shelter'
        ? Icons.home_work
        : (kind == 'report'
              ? Icons.campaign
              : (kind == 'adoption' ? Icons.assignment : Icons.pets));
    return Card(
      margin: const EdgeInsets.only(top: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () async {
          final changed = await Navigator.push<bool>(
            context,
            MaterialPageRoute(
              builder: (_) => DetailPage(item: item, kind: kind),
            ),
          );
          if (changed == true) onChanged?.call();
        },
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
    Map<String, dynamic> extra, {
    bool image = false,
  }) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FormPage(
          title: title,
          path: path,
          fields: fields,
          draftKey: draft,
          extra: extra,
          allowImage: image,
        ),
      ),
    );
  }

  Future<void> editReport() async {
    final id = '${widget.item['id']}';
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => FormPage(
          title: 'แก้ไขรายงาน',
          path: reportsPath,
          fields: reportFields,
          draftKey: 'edit_$id',
          extra: const {},
          allowImage: true,
          editId: id,
          initial: widget.item,
        ),
      ),
    );
    if (ok == true && mounted) Navigator.pop(context, true);
  }

  Future<void> deleteReport() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('ลบรายงานนี้?'),
        content: const Text('ลบแล้วไม่สามารถกู้คืนได้'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('ลบ'),
          ),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await deleteOne(reportsPath, '${widget.item['id']}');
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final con = asMap(it['contact']);
    final credit = it['image_credit'];
    final isAnimal = widget.kind == 'animal';
    final isReport = widget.kind == 'report' && it['id'] != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(titleOf(it)),
        actions: [
          if (isAnimal) FavButton(item: it),
          if (isReport)
            IconButton(
              icon: const Icon(Icons.edit),
              tooltip: 'แก้ไข',
              onPressed: editReport,
            ),
          if (isReport)
            IconButton(
              icon: const Icon(Icons.delete),
              tooltip: 'ลบ',
              onPressed: deleteReport,
            ),
        ],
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
                          image: true,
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

class FormPage extends StatefulWidget {
  final String title, path, draftKey;
  final List<F> fields;
  final Map<String, dynamic> extra;
  final bool allowImage;
  final String? editId;
  final Map? initial;
  const FormPage({
    super.key,
    required this.title,
    required this.path,
    required this.fields,
    required this.draftKey,
    required this.extra,
    this.allowImage = false,
    this.editId,
    this.initial,
  });
  @override
  State<FormPage> createState() => _FormPageState();
}

class _FormPageState extends State<FormPage> {
  final ctrls = <String, TextEditingController>{};
  final formKey = GlobalKey<FormState>();
  bool sending = false;
  String? error;
  String? imageData;
  Uint8List? imageBytes;

  bool get editing => widget.editId != null;

  @override
  void initState() {
    super.initState();
    Map draft = {};
    if (editing) {
      for (final f in widget.fields) {
        final v = flatGet(widget.initial ?? {}, f.key);
        draft[f.key] = v == null ? '' : '$v';
      }
    } else {
      try {
        draft = asMap(jsonDecode(prefs.getString(widget.draftKey) ?? '{}'));
      } catch (_) {}
    }
    for (final f in widget.fields) {
      final c = TextEditingController(text: '${draft[f.key] ?? ''}');
      if (!editing) c.addListener(saveDraft);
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

  Future<void> pickImage() async {
    try {
      final x = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        imageQuality: 70,
      );
      if (x == null) return;
      final bytes = await x.readAsBytes();
      if (bytes.length > 700 * 1024) {
        setState(() => error = 'รูปใหญ่เกินไป เลือกรูปที่เล็กกว่านี้');
        return;
      }
      setState(() {
        imageBytes = bytes;
        imageData = 'data:image/jpeg;base64,${base64Encode(bytes)}';
        error = null;
      });
    } catch (_) {
      if (mounted) setState(() => error = 'เปิดแกลเลอรีไม่ได้');
    }
  }

  String? validate(F f, String? v) {
    final t = (v ?? '').trim();
    if (f.required && t.isEmpty) return 'กรุณากรอก';
    if (f.key.endsWith('email') && t.isNotEmpty && !emailRegex.hasMatch(t)) {
      return 'รูปแบบอีเมลไม่ถูกต้อง';
    }
    return null;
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
      if (imageData != null) body['image_url'] = imageData;
      String? id;
      if (editing) {
        id = widget.editId;
        await putJson(widget.path, id!, body);
      } else {
        id = await postJson(widget.path, body);
      }
      if (id == null) {
        throw 'บันทึกแล้วแต่ไม่ได้รับ id กลับมา ตรวจรายการอีกครั้ง';
      }
      final saved = await fetchOne(widget.path, id);
      if (saved == null) {
        throw 'ส่งแล้วแต่อ่านกลับมาตรวจไม่พบ ข้อมูลที่กรอกยังอยู่ ลองส่งอีกครั้ง';
      }
      if (!editing) await prefs.remove(widget.draftKey);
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
                  keyboardType: f.key.endsWith('email')
                      ? TextInputType.emailAddress
                      : null,
                  decoration: InputDecoration(
                    labelText: f.required ? '${f.label} *' : f.label,
                    border: const OutlineInputBorder(),
                  ),
                  validator: (v) => validate(f, v),
                ),
              ),
            if (widget.allowImage)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    OutlinedButton.icon(
                      onPressed: sending ? null : pickImage,
                      icon: const Icon(Icons.add_photo_alternate),
                      label: Text(
                        imageBytes == null ? 'แนบรูปภาพ' : 'เปลี่ยนรูป',
                      ),
                    ),
                    if (imageBytes != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Stack(
                          alignment: Alignment.topRight,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.memory(
                                imageBytes!,
                                height: 180,
                                width: double.infinity,
                                fit: BoxFit.cover,
                              ),
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.cancel,
                                color: Colors.white,
                              ),
                              onPressed: () => setState(() {
                                imageBytes = null;
                                imageData = null;
                              }),
                            ),
                          ],
                        ),
                      ),
                  ],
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
                    : (error != null
                          ? 'ส่งอีกครั้ง'
                          : (editing ? 'บันทึกการแก้ไข' : 'ส่งข้อมูล')),
              ),
            ),
            const SizedBox(height: 8),
            if (!editing)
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

class FavPage extends StatelessWidget {
  const FavPage({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('❤️ รายการโปรด'),
        actions: [
          const DarkButton(),
          IconButton(
            tooltip: 'ออกจากระบบ',
            icon: const Icon(Icons.logout),
            onPressed: () => logout(context),
          ),
        ],
      ),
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
