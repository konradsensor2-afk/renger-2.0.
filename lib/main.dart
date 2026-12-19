// RengerNFCpatrol – aplikacja dla ochrony (Android).
// Zdjęcia pojazdów, zgłoszenia, raporty i patrol NFC (rogger). Wszystko trafia e-mailem (Gmail) do programu Manager.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server/gmail.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'package:nfc_manager/nfc_manager_android.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const kRed = Color(0xFFE53935); // kolor ostrzeżeń i zdarzeń
const kOrange = Color(0xFF00E676); // neonowa zieleń akcji
const kBg = Color(0xFF020A0A);
const kPanel = Color(0xFF07191B);
const kGreen = Color(0xFF00E676);
const jsonStart = '-----RENGER-PATROL-JSON-----';
const jsonEnd = '-----KONIEC-----';
const dni = ['poniedziałek', 'wtorek', 'środa', 'czwartek', 'piątek', 'sobota', 'niedziela'];

const supabaseUrl = 'https://asuczudczefjjrubjxzh.supabase.co';
const supabasePublishableKey = 'sb_publishable_qb0NHn3POt1PHyFkCdxOkA_J8zOPK85';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(url: supabaseUrl, anonKey: supabasePublishableKey);
  runApp(const MyApp());
}

String two(int n) => n.toString().padLeft(2, '0');
String czas(DateTime t) => '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
String dzienTxt(DateTime t) => '${dni[t.weekday - 1]} ${two(t.day)}.${two(t.month)}.${t.year}';
// ---------------- odczyt tablicy rejestracyjnej ze zdjęcia (ML Kit, w telefonie, bez internetu) ----------------
final _wzorTablicy = RegExp(r'^[A-Z]{1,3}[0-9A-Z]{3,6}$');

int _ocena(String k) {
  // im wyższa, tym bardziej wygląda na polską tablicę: 2-3 litery + 4-5 znaków, razem 7-8, z cyframi
  if (!_wzorTablicy.hasMatch(k) || !RegExp(r'[0-9]').hasMatch(k)) return -1;
  var o = 0;
  if (k.length == 7 || k.length == 8) o += 5;
  if (RegExp(r'^[A-Z]{2,3}[0-9]').hasMatch(k)) o += 3;
  if (RegExp(r'^[A-Z]{2,3}[0-9A-Z]{4,5}$').hasMatch(k)) o += 2;
  if (RegExp(r'[0-9]{3,}').hasMatch(k)) o += 1;
  return o;
}

Future<String?> odczytajTablice(String sciezka) async {
  final rec = TextRecognizer(script: TextRecognitionScript.latin);
  try {
    final wynik = await rec.processImage(InputImage.fromFilePath(sciezka));
    final kandydaci = <String>[];
    for (final b in wynik.blocks) {
      for (final l in b.lines) {
        var t = l.text.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9 ]'), ' ').trim();
        t = t.replaceFirst(RegExp(r'^PL\s+'), '');
        final zw = t.replaceAll(' ', '');
        kandydaci.add(zw.startsWith('PL') && zw.length >= 9 ? zw.substring(2) : zw);
        final cz = t.split(RegExp(r'\s+'));
        for (var i = 0; i + 1 < cz.length; i++) {
          kandydaci.add(cz[i] + cz[i + 1]);
        }
      }
    }
    String? najlepszy;
    var max = 0;
    for (final k in kandydaci) {
      final o = _ocena(k);
      if (o > max) {
        max = o;
        najlepszy = k;
      }
    }
    return najlepszy;
  } catch (_) {
    return null;
  } finally {
    rec.close();
  }
}

String typPliku(String sciezka) {
  final e = sciezka.toLowerCase().split('.').last;
  const m = {
    'pdf': 'application/pdf', 'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'xls': 'application/vnd.ms-excel',
    'csv': 'text/csv', 'doc': 'application/msword', 'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'png': 'image/png', 'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'txt': 'text/plain',
  };
  return m[e] ?? 'application/octet-stream';
}

String noweId() => '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32).toRadixString(16)}';

// ---------------- ustawienia ----------------
const _rengerSecureStorage = FlutterSecureStorage();

class Cfg {
  String email = '', haslo = '', manager = '', nazwa = '';
  String supabaseEmail = '', supabasePassword = '', licenseKey = '';
  bool get gotowe => email.contains('@') && haslo.isNotEmpty && manager.contains('@') && supabaseEmail.contains('@') && supabasePassword.isNotEmpty;

  static Future<Cfg> wczytaj() async {
    final p = await SharedPreferences.getInstance();
    final cfg = Cfg()
      ..email = p.getString('email') ?? ''
      ..haslo = p.getString('haslo') ?? ''
      ..manager = p.getString('manager') ?? ''
      ..nazwa = p.getString('nazwa') ?? ''
      ..supabaseEmail = p.getString('supabase_email') ?? ''
      ..supabasePassword = p.getString('supabase_password') ?? '';
    cfg.licenseKey = await _rengerSecureStorage.read(key: 'renger_license_key') ?? '';
    return cfg;
  }

  Future<void> zapisz() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('email', email.trim());
    await p.setString('haslo', haslo.replaceAll(' ', '').trim());
    await p.setString('manager', manager.trim());
    await p.setString('nazwa', nazwa.trim());
    await p.setString('supabase_email', supabaseEmail.trim());
    await p.setString('supabase_password', supabasePassword);
    final key = licenseKey.trim().toUpperCase();
    if (key.isEmpty) {
      await _rengerSecureStorage.delete(key: 'renger_license_key');
    } else {
      await _rengerSecureStorage.write(key: 'renger_license_key', value: key);
    }
  }
}

// ---------------- wysyłka do Managera ----------------
Future<String?> wyslij(Cfg c, String temat, String tekst, Map<String, dynamic> dane, List<String> zdjecia, String etykieta,
    {List<String>? etykiety}) async {
  final t = DateTime.now();
  final msg = Message()
    ..from = Address(c.email, c.nazwa.isEmpty ? 'Ochrona' : c.nazwa)
    ..recipients.add(c.manager)
    ..subject = temat
    ..text = [tekst, '', '— wysłano z aplikacji RengerNFCpatrol', '', 'Dane dla programu (nie edytuj):', jsonStart, jsonEncode(dane), jsonEnd].join('\n')
    ..attachments = [
      for (var i = 0; i < zdjecia.length; i++)
        FileAttachment(File(zdjecia[i]),
            contentType: typPliku(zdjecia[i]),
            fileName: etykiety != null && i < etykiety.length && etykiety[i].contains('.')
                ? etykiety[i]
                : '${two(t.hour)}-${two(t.minute)}-${two(t.second)} $etykieta ${etykiety != null && i < etykiety.length ? etykiety[i] : i + 1}.jpg')
    ];
  try {
    await send(msg, gmail(c.email, c.haslo)).timeout(const Duration(seconds: 90));
    return null;
  } on MailerException catch (e) {
    final s = e.toString();
    if (s.contains('Authentication') || s.contains('535') || s.contains('Username')) {
      return 'Gmail odrzucił logowanie. Sprawdź adres i HASŁO APLIKACJI Google w Ustawieniach.';
    }
    return 'Nie wysłano: $s';
  } on SocketException {
    return 'Brak internetu. Sprawdź Wi-Fi / dane komórkowe i spróbuj ponownie.';
  } catch (e) {
    return 'Nie wysłano: $e';
  }
}


// ---------------- wspólna synchronizacja danych z Managerem ----------------
Future<String> _rengerDeviceId() async {
  final prefs = await SharedPreferences.getInstance();
  var id = prefs.getString('renger_installation_id');
  if (id == null || id.length < 32) {
    final random = Random.secure();
    id = List.generate(32, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    await prefs.setString('renger_installation_id', id);
  }
  return id;
}

Future<void> _sprawdzLicencjeRenger(Cfg cfg) async {
  final deviceId = await _rengerDeviceId();
  final response = await Supabase.instance.client.functions.invoke(
    'renger-activate-license',
    body: {
      'key': cfg.licenseKey.trim(),
      'device_id': deviceId,
      'device_label': cfg.nazwa.trim().isEmpty ? 'Renger NFC Patrol' : cfg.nazwa.trim(),
    },
  );
  final data = response.data;
  if (response.status < 200 || response.status >= 300 || data is! Map || data['ok'] != true) {
    final message = data is Map ? (data['error']?.toString() ?? 'Licencja RENGER jest nieaktywna.') : 'Nie udało się potwierdzić licencji RENGER.';
    throw Exception(message);
  }
}

Future<User> zalogujUrzadzenie(Cfg cfg) async {
  final client = Supabase.instance.client;
  final email = cfg.supabaseEmail.trim();
  if (email.isEmpty || cfg.supabasePassword.isEmpty) {
    throw Exception('Brak konta synchronizacji Supabase. Uzupełnij e-mail i hasło konta urządzenia w Ustawieniach.');
  }
  var user = client.auth.currentUser;
  if (user == null || (user.email ?? '').toLowerCase() != email.toLowerCase()) {
    await client.auth.signOut();
    final result = await client.auth.signInWithPassword(email: email, password: cfg.supabasePassword);
    user = result.user;
  }
  if (user == null) throw Exception('Logowanie urządzenia do Supabase nie powiodło się.');
  await _sprawdzLicencjeRenger(cfg);
  return user;
}

String _isoRenger(dynamic value) {
  if (value == null || '$value'.isEmpty) return DateTime.now().toUtc().toIso8601String();
  final parsed = DateTime.tryParse('$value'.replaceFirst(' ', 'T'));
  return (parsed ?? DateTime.now()).toUtc().toIso8601String();
}

Future<void> zapiszZgloszenieDoSupabase({required Cfg cfg, required Map<String, dynamic> dane, required String? photoPath}) async {
  final client = Supabase.instance.client;
  final user = await zalogujUrzadzenie(cfg);
  final id = '${dane['id']}';
  await client.from('renger_incidents').upsert({
    'id': id, 'user_id': user.id, 'employee': dane['nazwa'],
    'category': dane['rodzaj'] ?? 'Zgłoszenie', 'location': dane['lokalizacja'] ?? dane['obiekt'],
    'priority': dane['priorytet'] ?? 'Normalne', 'description': dane['opis'],
    'occurred_at': _isoRenger(dane['czas']), 'status': 'new', 'payload': dane,
  }, onConflict: 'id');

  if (photoPath != null) {
    final file = File(photoPath);
    if (!await file.exists()) throw Exception('Nie znaleziono zdjęcia zgłoszenia.');
    final ext = photoPath.split('.').last.toLowerCase();
    final safeExt = ['jpg', 'jpeg', 'png', 'webp'].contains(ext) ? ext : 'jpg';
    final mime = safeExt == 'png' ? 'image/png' : (safeExt == 'webp' ? 'image/webp' : 'image/jpeg');
    final storagePath = '${user.id}/incidents/${id}_1_${DateTime.now().millisecondsSinceEpoch}.$safeExt';
    await client.storage.from('renger-photos').upload(storagePath, file, fileOptions: FileOptions(contentType: mime, upsert: false));
    await client.from('renger_photos').upsert({
      'id': '${id}_1', 'user_id': user.id, 'incident_id': id, 'storage_path': storagePath,
      'file_name': 'zgloszenie_${id}.$safeExt', 'mime_type': mime,
      'caption': 'Zdjęcie zgłoszenia', 'created_at': _isoRenger(dane['czas']),
    }, onConflict: 'id');
  }
}

Future<void> zapiszRaportDoSupabase({required Cfg cfg, required Map<String, dynamic> dane}) async {
  final client = Supabase.instance.client;
  final user = await zalogujUrzadzenie(cfg);
  final id = '${dane['id']}';
  await client.from('renger_reports').upsert({
    'id': id, 'user_id': user.id, 'report_type': dane['rodzaj'] ?? 'Inny raport',
    'title': dane['rodzaj'] ?? 'Raport', 'content': dane['tresc'] ?? '',
    'payload': dane, 'created_at': _isoRenger(dane['czas']),
  }, onConflict: 'id');
}

Future<void> zapiszPatrolDoSupabase({required Cfg cfg, required Map<String, dynamic> dane}) async {
  final client = Supabase.instance.client;
  final user = await zalogujUrzadzenie(cfg);
  final punkty = (dane['punkty'] as List? ?? const []);
  final braki = (dane['braki'] as List? ?? const []);
  final total = (dane['wszystkie'] as num?)?.toInt() ?? punkty.length;
  await client.from('renger_patrols').upsert({
    'id': '${dane['id']}', 'user_id': user.id, 'employee': dane['nazwa'],
    'object_name': dane['obiekt'] ?? cfg.nazwa,
    'started_at': _isoRenger(dane['czas']), 'finished_at': _isoRenger(dane['koniec']),
    'total_points': total, 'scanned_points': punkty.length, 'missing_points': braki,
    'status': braki.isEmpty ? 'completed' : 'incomplete', 'payload': dane,
    'category': 'patrol_nfc',
  }, onConflict: 'id');
}

 // ---------------- awizacje z programu Renger Ochrona Patrol: czy pojazd ma awizację ----------------
String normTablica(String s) => s.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

class WynikAwizacji {
  final bool sprawdzono, ma;
  final Map<String, dynamic>? awizacja;
  final String? blad;
  const WynikAwizacji({required this.sprawdzono, required this.ma, this.awizacja, this.blad});
  /// Status zapisywany w Managerze (zakładka Samochody).
  String get status => !sprawdzono ? 'recorded' : (ma ? 'awizacja OK' : 'BRAK AWIZACJI');
}

Future<WynikAwizacji> sprawdzAwizacje(Cfg cfg, String rejestracja) async {
  final r = normTablica(rejestracja);
  if (r.length < 3 || r == 'NIEODCZYTANY') {
    return const WynikAwizacji(sprawdzono: false, ma: false, blad: 'brak numeru do sprawdzenia');
  }
  try {
    await zalogujUrzadzenie(cfg);
    final t = DateTime.now();
    final dzis = '${t.year}-${two(t.month)}-${two(t.day)}';
    final rows = await Supabase.instance.client
        .from('renger_awizacje')
        .select('id,nr,typ,temat,osoby,firma,telefon,karty,tablice,wazna_od,wazna_do,status,ladunek')
        .contains('tablice', [r])
        .lte('wazna_od', dzis)
        .gte('wazna_do', dzis)
        .inFilter('status',['oczekuje','zatwierdzona','na terenie','oczekująca','oczekujaca','in','pending','approved'])
        .limit(1)
        .timeout(const Duration(seconds: 20));
    final lista = List<Map<String, dynamic>>.from(rows);
    return WynikAwizacji(sprawdzono: true, ma: lista.isNotEmpty, awizacja: lista.isEmpty ? null : lista.first);
  } on SocketException {
    return const WynikAwizacji(sprawdzono: false, ma: false, blad: 'brak internetu');
  } catch (e) {
    return WynikAwizacji(sprawdzono: false, ma: false, blad: '$e');
  }
}

String opisAwizacji(WynikAwizacji w) {
  if (!w.sprawdzono) return 'Awizacja: nie sprawdzono (${w.blad ?? 'błąd'})';
  final a = w.awizacja;
  if (a == null) return 'Awizacja: BRAK AWIZACJI';
  return 'Awizacja: MA AWIZACJĘ ${a['nr'] ?? ''} – ${a['osoby'] ?? ''} ${a['firma'] ?? ''}'.trim();
}

class AwizacjaKarta extends StatelessWidget {
  final WynikAwizacji w;
  const AwizacjaKarta(this.w, {super.key});
  @override
  Widget build(BuildContext context) {
    if (!w.sprawdzono) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFF332600), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.amber)),
        child: Text('Nie sprawdzono awizacji: ${w.blad ?? 'błąd'}', style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.w700)),
      );
    }
    final a = w.awizacja;
    final kolor = w.ma ? kGreen : kRed;
    String pole(String k) => '${a?[k] ?? ''}'.trim();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: w.ma ? const Color(0xFF07291A) : const Color(0xFF2A0610), borderRadius: BorderRadius.circular(14), border: Border.all(color: kolor, width: 2)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(w.ma ? '✓ MA AWIZACJĘ' : '✗ BRAK AWIZACJI', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: kolor)),
        const SizedBox(height: 6),
        if (a == null)
          const Text('Pojazd nie jest awizowany na dziś. Zatrzymaj go i powiadom ochronę na bramie.', style: TextStyle(color: Colors.white))
        else ...[
          Text(pole('osoby'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Colors.white)),
          Text([pole('firma'), pole('typ'), pole('nr')].where((x) => x.isNotEmpty).join(' · '), style: const TextStyle(color: Color(0xFFB7CBC4))),
          if (pole('karty').isNotEmpty) Text('Karta: ${pole('karty')}', style: const TextStyle(color: kGreen, fontWeight: FontWeight.w800)),
          if (pole('ladunek').isNotEmpty) Text('Ładunek: ${pole('ladunek')}', style: const TextStyle(color: Colors.white)),
          if (pole('telefon').isNotEmpty) Text('Telefon: ${pole('telefon')}', style: const TextStyle(color: Colors.white)),
          Text('Ważna: ${pole('wazna_od')} – ${pole('wazna_do')}', style: const TextStyle(color: Color(0xFFB7CBC4))),
        ],
      ]),
    );
  }
}

// ---------------- synchronizacja zdjęć z Supabase ----------------
Future<void> wyslijZdjeciaDoSupabase({required Cfg cfg, required String recordId, required String rejestracja, required DateTime observedAt, required List<String> paths, required List<String> captions, String status = 'recorded', Map<String, dynamic>? awizacja}) async {
  final client = Supabase.instance.client;
  final user = await zalogujUrzadzenie(cfg);
  String? firstStoragePath;
  for (var i = 0; i < paths.length; i++) {
    final file = File(paths[i]);
    if (!await file.exists()) throw Exception('Nie znaleziono pliku zdjęcia.');
    final ext = paths[i].split('.').last.toLowerCase();
    final safeExt = ['jpg','jpeg','png','webp'].contains(ext) ? ext : 'jpg';
    final mime = safeExt == 'png' ? 'image/png' : (safeExt == 'webp' ? 'image/webp' : 'image/jpeg');
    final storagePath = '${user.id}/${recordId}_${i + 1}_${DateTime.now().millisecondsSinceEpoch}.$safeExt';
    firstStoragePath ??= storagePath;
    await client.storage.from('renger-photos').upload(storagePath, file, fileOptions: FileOptions(contentType: mime, upsert: false));
    await client.from('renger_photos').upsert({
      'id': '${recordId}_${i + 1}',
      'user_id': user.id,
      'storage_path': storagePath,
      'file_name': '${rejestracja}_${captions[i]}.$safeExt',
      'mime_type': mime,
      'caption': 'Pojazd ${rejestracja} – ${captions[i]}',
      'created_at': observedAt.toUtc().toIso8601String(),
    });
  }
  await client.from('renger_vehicles').upsert({
    'id': recordId, 'user_id': user.id, 'registration': rejestracja,
    'employee': cfg.nazwa, 'location': cfg.nazwa, 'status': status,
    'photo_path': firstStoragePath,
    'observed_at': observedAt.toUtc().toIso8601String(),
    'payload': {'photo_captions': captions, if (awizacja != null) 'awizacja': awizacja},
  }, onConflict: 'id');
}

// ---------------- aplikacja ----------------
class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'RengerNFCpatrol',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: kGreen, brightness: Brightness.dark, primary: kGreen, secondary: kGreen),
          scaffoldBackgroundColor: kBg,
          cardTheme: CardThemeData(color: kPanel, elevation: 3, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: Color(0xFF124D3A)))),
          appBarTheme: const AppBarTheme(backgroundColor: kBg, foregroundColor: Colors.white, elevation: 0),
          navigationBarTheme: NavigationBarThemeData(backgroundColor: const Color(0xFF03110E), indicatorColor: const Color(0xFF005B35), labelTextStyle: WidgetStateProperty.all(const TextStyle(color: Colors.white))),
          useMaterial3: true,
          inputDecorationTheme: InputDecorationTheme(filled: true, fillColor: kPanel, border: OutlineInputBorder(borderRadius: BorderRadius.circular(12))),
        ),
        home: const Start(),
      );
}

class Start extends StatefulWidget {
  const Start({super.key});
  @override
  State<Start> createState() => _StartState();
}

class _StartState extends State<Start> {
  Cfg? cfg;
  int tab = 0;

  @override
  void initState() { super.initState(); _wczytaj(); }

  Future<void> _wczytaj() async {
    final c = await Cfg.wczytaj();
    if (!mounted) return;
    setState(() => cfg = c);
    if (!c.gotowe) WidgetsBinding.instance.addPostFrameCallback((_) => _ustawienia());
  }

  Future<void> _ustawienia() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => Ustawienia(cfg: cfg!)));
    _wczytaj();
  }

  @override
  Widget build(BuildContext context) {
    final c = cfg;
    final pages = c == null ? <Widget>[] : <Widget>[
      RengerHomePage(cfg: c, onNavigate: (i) => setState(() => tab = i)),
      PatrolPage(cfg: c, aktywna: tab == 1),
      ZgloszeniePage(cfg: c),
      FotoPage(cfg: c),
      RaportPage(cfg: c),
      GateInbox(key:ValueKey(c.supabaseEmail),cfg:c),
    ];
    // Aplikacja działa jako ekran główny telefonu: przycisk Wstecz nie zamyka jej, tylko wraca na Start.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && tab != 0) setState(() => tab = 0);
      },
      child: Scaffold(
      appBar: AppBar(
        title: const Text('RengerNFCpatrol', style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: .3)),
        actions: [IconButton(onPressed: c == null ? null : _ustawienia, icon: const Icon(Icons.settings, color: kGreen), tooltip: 'Ustawienia')],
      ),
      body: c == null ? const Center(child: CircularProgressIndicator()) : IndexedStack(index: tab, children: pages),
      bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
        if (c != null) MediaQuery.removePadding(context: context, removeBottom: true, child: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (i) => setState(() => tab = i),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Start'),
            NavigationDestination(icon: Icon(Icons.nfc), label: 'Patrol NFC'),
            NavigationDestination(icon: Icon(Icons.warning_amber), label: 'Zdarzenia'),
            NavigationDestination(icon: Icon(Icons.directions_car), label: 'Pojazdy'),
            NavigationDestination(icon: Icon(Icons.bar_chart), label: 'Raporty'),
            NavigationDestination(icon: Icon(Icons.mail_outline), label: 'Awizacje'),
          ],
        )),
        const SafeArea(top: false, child: TelefonDock()),
      ]),
    ),
    );
  }
}

// ---------------- pasek telefonu: Telefon, Wiadomości, Aparat, Ustawienia, internet ----------------
// Otwiera systemowe aplikacje telefonu. Próbuje kolejnych intencji, aż któraś zadziała.
Future<void> otworzSystemowa(BuildContext context, String nazwa, List<AndroidIntent> proby) async {
  for (final i in proby) {
    try {
      if (await i.canResolveActivity() == true) {
        await i.launch();
        return;
      }
    } catch (_) {}
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Nie udało się otworzyć: $nazwa')));
  }
}

const _nowyTask = [Flag.FLAG_ACTIVITY_NEW_TASK];

class TelefonDock extends StatefulWidget {
  const TelefonDock({super.key});
  @override
  State<TelefonDock> createState() => _TelefonDockState();
}

class _TelefonDockState extends State<TelefonDock> {
  List<ConnectivityResult> net = const [];
  StreamSubscription<List<ConnectivityResult>>? sub;

  @override
  void initState() {
    super.initState();
    _sprawdzSiec();
    sub = Connectivity().onConnectivityChanged.listen((r) { if (mounted) setState(() => net = r); });
  }

  Future<void> _sprawdzSiec() async {
    try {
      final r = await Connectivity().checkConnectivity();
      if (mounted) setState(() => net = r);
    } catch (_) {}
  }

  @override
  void dispose() { sub?.cancel(); super.dispose(); }

  bool get online => net.any((r) => r == ConnectivityResult.wifi || r == ConnectivityResult.mobile || r == ConnectivityResult.ethernet);
  String get netTxt => net.contains(ConnectivityResult.wifi) ? 'Wi-Fi'
      : net.contains(ConnectivityResult.mobile) ? 'Dane SIM'
      : net.contains(ConnectivityResult.ethernet) ? 'Ethernet' : 'Brak sieci';

  Widget _btn(IconData ic, String t, Color k, VoidCallback f) => Expanded(
    child: InkWell(
      onTap: f,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 42, height: 42,
            decoration: BoxDecoration(color: k, borderRadius: BorderRadius.circular(13)),
            child: Icon(ic, color: Colors.white, size: 22),
          ),
          const SizedBox(height: 3),
          Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10.5, color: Colors.white70)),
        ]),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(color: Color(0xFF010707), border: Border(top: BorderSide(color: Color(0xFF124D3A)))),
    padding: const EdgeInsets.fromLTRB(6, 4, 6, 2),
    child: Row(children: [
      _btn(Icons.call, 'Telefon', const Color(0xFF1E9E55), () => otworzSystemowa(context, 'Telefon', [
        AndroidIntent(action: 'android.intent.action.DIAL', flags: _nowyTask),
      ])),
      _btn(Icons.sms, 'Wiadomości', const Color(0xFF2F6FE0), () => otworzSystemowa(context, 'Wiadomości', [
        AndroidIntent(action: 'android.intent.action.MAIN', category: 'android.intent.category.APP_MESSAGING', flags: _nowyTask),
        AndroidIntent(action: 'android.intent.action.VIEW', data: 'sms:', flags: _nowyTask),
        AndroidIntent(action: 'android.intent.action.SENDTO', data: 'smsto:', flags: _nowyTask),
      ])),
      _btn(Icons.photo_camera, 'Aparat', const Color(0xFF4B5563), () => otworzSystemowa(context, 'Aparat', [
        AndroidIntent(action: 'android.media.action.STILL_IMAGE_CAMERA', flags: _nowyTask),
        AndroidIntent(action: 'android.media.action.IMAGE_CAPTURE', flags: _nowyTask),
      ])),
      _btn(Icons.settings, 'Ustawienia', const Color(0xFF6B7280), () => otworzSystemowa(context, 'Ustawienia', [
        AndroidIntent(action: 'android.settings.SETTINGS', flags: _nowyTask),
      ])),
      _btn(online ? Icons.signal_cellular_alt : Icons.signal_cellular_off, netTxt, online ? const Color(0xFF005B35) : kRed,
        () => otworzSystemowa(context, 'Sieć komórkowa', [
          AndroidIntent(action: 'android.settings.DATA_ROAMING_SETTINGS', flags: _nowyTask),
          AndroidIntent(action: 'android.settings.WIRELESS_SETTINGS', flags: _nowyTask),
        ])),
    ]),
  );
}

class RengerHomePage extends StatelessWidget {
  final Cfg cfg;
  final ValueChanged<int> onNavigate;
  const RengerHomePage({super.key, required this.cfg, required this.onNavigate});

  Widget _tile(IconData icon, String title, String subtitle, int tab, {Color accent = kGreen}) =>
      Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onNavigate(tab),
          child: Container(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF0A3025), Color(0xFF06141A)],
                begin: Alignment.topLeft, end: Alignment.bottomRight,
              ),
              border: Border.all(color: const Color(0xFF126344)),
              borderRadius: BorderRadius.circular(16),
            ),
            padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 10),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 39, color: accent),
              const SizedBox(height: 9),
              Text(title, textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15, height: 1.15, fontWeight: FontWeight.w800, color: Colors.white)),
              const SizedBox(height: 5),
              Text(subtitle, textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 11, color: Color(0xFFB6D0C7))),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 20),
    children: [
      Container(
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: kGreen, width: 1.4),
          gradient: const LinearGradient(
            colors: [Color(0xFF07552F), Color(0xFF03100F), Color(0xFF02090D)],
            begin: Alignment.topLeft, end: Alignment.bottomRight,
          ),
          boxShadow: const [BoxShadow(color: Color(0x4400E676), blurRadius: 20, spreadRadius: 1)],
        ),
        child: Column(children: [
          Container(
            width: 88, height: 88,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: kGreen, width: 3),
              boxShadow: const [BoxShadow(color: Color(0x9900E676), blurRadius: 20)],
            ),
            child: const Icon(Icons.shield_outlined, size: 58, color: kGreen),
          ),
          const SizedBox(height: 10),
          const Text('RengerNFCpatrol',
            style: TextStyle(fontSize: 25, fontWeight: FontWeight.w900, letterSpacing: .2, color: Colors.white)),
          const Text('SYSTEM PATROLU I OCHRONY',
            style: TextStyle(fontSize: 12, letterSpacing: 1.5, color: Color(0xFFD1E8DE))),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF063D27),
              borderRadius: BorderRadius.circular(30),
              border: Border.all(color: kGreen),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(cfg.gotowe ? Icons.check_circle : Icons.warning_amber,
                color: cfg.gotowe ? kGreen : const Color(0xFFFFC857), size: 17),
              const SizedBox(width: 7),
              Flexible(child: Text(
                cfg.gotowe ? 'Połączono – synchronizacja Managera aktywna' : 'Skonfiguruj połączenie w ustawieniach',
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
              )),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 14),
      GridView.count(
        shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
        crossAxisCount: 2, crossAxisSpacing: 10, mainAxisSpacing: 10,
        childAspectRatio: 1.12,
        children: [
          _tile(Icons.shield, 'Patrole NFC', 'Obchody i punkty', 1),
          _tile(Icons.directions_car_filled, 'Zdjęcia pojazdów', 'Dokumentacja aut', 3),
          _tile(Icons.warning_amber_rounded, 'Zgłoszenia zdarzeń', 'Incydenty i uwagi', 2, accent: const Color(0xFFFFC857)),
          _tile(Icons.bar_chart_rounded, 'Raporty', 'Historia i eksport', 4),
        ],
      ),
      const SizedBox(height: 12),
      Card(
        child: ListTile(
          leading: const CircleAvatar(backgroundColor: Color(0xFF0B3828), child: Icon(Icons.admin_panel_settings, color: kGreen)),
          title: const Text('Tryb administratora', style: TextStyle(fontWeight: FontWeight.w800)),
          subtitle: Text(cfg.nazwa.isEmpty ? 'Urządzenie ochrony' : cfg.nazwa),
          trailing: const Icon(Icons.settings, color: kGreen),
        ),
      ),
      Container(
        margin: const EdgeInsets.only(top: 4),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(15),
          gradient: const LinearGradient(colors: [Color(0xFF082E37), Color(0xFF07151B)]),
          border: Border.all(color: const Color(0xFF15516A)),
        ),
        child: const Row(children: [
          Icon(Icons.security, size: 34, color: Color(0xFF4CC9F0)),
          SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Bezpieczeństwo pod kontrolą', style: TextStyle(fontWeight: FontWeight.w900, color: Colors.white)),
            SizedBox(height: 3),
            Text('Patrole NFC • Zdarzenia • Pojazdy • Raporty', style: TextStyle(fontSize: 11, color: Color(0xFFB7D2DC))),
          ])),
        ]),
      ),
    ],
  );
}

// ---------------- 1. zdjęcia pojazdu ----------------
class FotoPage extends StatefulWidget {
  final Cfg cfg;
  const FotoPage({super.key, required this.cfg});
  @override
  State<FotoPage> createState() => _FotoPageState();
}

class _FotoPageState extends State<FotoPage> {
  String? przod, tyl;              // zdjęcia czekające na wysłanie (np. po błędzie internetu)
  String? odczytPrzod, odczytTyl;  // numery odczytane ze zdjęć
  bool wysylam = false, czytam = false;
  // ostatnio wysłane – tu można poprawić numer PO wysłaniu
  String? ostId, ostRej, ostPrzod, ostTyl;
  WynikAwizacji? ostWynik, recznyWynik;
  final recznyNr = TextEditingController();
  bool sprawdzam = false;
  DateTime? ostCzas;

  Future<String?> _cykaj() async {
    final x = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1600, maxHeight: 1600, imageQuality: 85);
    return x?.path;
  }

  /// Jeden przycisk: aparat PRZÓD -> aparat TYŁ -> odczyt numeru -> decyzja ochrony.
  Future<void> _seria() async {
    if(widget.cfg.supabaseEmail.isEmpty)return _info('Skonfiguruj konto urządzenia',blad:true);
    try {
      _info('Zdjęcie 1/2: PRZÓD pojazdu');
      final p = await _cykaj();
      if (p == null || !mounted) return;
      _info('Zdjęcie 2/2: TYŁ pojazdu');
      final t = await _cykaj();
      if (t == null || !mounted) {await File(p).delete();if(t!=null)await File(t).delete();return;}
      setState(() {
        przod = p;
        tyl = t;
        czytam = true;
      });
      final w = await Future.wait([odczytajTablice(p), odczytajTablice(t)]);
      if (!mounted) return;
      setState(() {
        czytam = false;
        odczytPrzod = w[0];
        odczytTyl = w[1];
      });
      await _wyslij();
    } catch (e) {
      if (mounted) setState(() => czytam = false);
      _info('Aparat niedostępny: $e', blad: true);
    }
  }

  Future<void> _dropPictures() async {
    final files=[przod,tyl];
    if(mounted) setState((){przod=tyl=odczytPrzod=odczytTyl=null;});
    for(final path in files) {
      if(path!=null) {try {await File(path).delete();} catch(_){if(mounted)_info('Nie udało się usunąć pliku z pamięci podręcznej.',blad:true);}}
    }
  }

  Future<void> _wyslij() async {
    if(wysylam || przod==null || tyl==null)return;
    setState(()=>wysylam=true);
    var nr=odczytPrzod??odczytTyl??'';
    try {
      while(mounted){
        final r=normTablica(nr);
        final wynik=await sprawdzAwizacje(widget.cfg,r);
        if(!mounted)return;
        if(wynik.sprawdzono&&!wynik.ma) gateAlarm();
        final choice=await showDialog<String>(context:context,barrierDismissible:false,builder:(ctx)=>AlertDialog(
          title:Text(r.isEmpty?'Wpisz tablicę':r),
          content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
            Row(children:[_mini(przod!,'Przód'),_mini(tyl!,'Tył')]),
            if(odczytPrzod!=odczytTyl)Text('Sprawdź odczyty: ${odczytPrzod??"—"} / ${odczytTyl??"—"}'),
            AwizacjaKarta(wynik),
            TextFormField(initialValue:r,onChanged:(v)=>nr=v,textCapitalization:TextCapitalization.characters,decoration:const InputDecoration(labelText:'Numer rejestracyjny')),
            const Text('Zdjęcia są na telefonie. Wybierz, co przesłać do Managera.'),
          ])),
          actions:[
            TextButton(onPressed:()=>Navigator.pop(ctx,'retry'),child:const Text('Sprawdź ponownie')),
            if(r.length>=3)TextButton(onPressed:()=>Navigator.pop(ctx,'text'),child:const Text('Powiadom bez zdjęć')),
            if(r.length>=3)FilledButton(onPressed:()=>Navigator.pop(ctx,'photo'),child:const Text('Wyślij oba zdjęcia do Managera')),
            TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Anuluj i usuń zdjęcia')),
          ]));
        if(!mounted)return;
        if(choice==null){await _dropPictures();return;}
        if(choice=='retry'||normTablica(nr)!=r)continue;
        final photo=choice=='photo';
        final t=DateTime.now(), id=noweId();
        await wyslijZdjeciaDoSupabase(cfg:widget.cfg,recordId:id,rejestracja:r,observedAt:t,
          paths:photo?[przod!,tyl!]:<String>[],captions:photo?['przod','tyl']:<String>[],status:wynik.status,awizacja:wynik.awizacja);
        if(!mounted)return;
        if(photo){
          setState((){ostId=id;ostRej=r;ostPrzod=przod;ostTyl=tyl;ostCzas=t;ostWynik=wynik;przod=tyl=odczytPrzod=odczytTyl=null;});
        }else{await _dropPictures();}
        if(mounted)_info(photo?'Przesłano zdjęcia do Managera':'Przesłano informację bez zdjęć');
        return;
      }
    }catch(e){if(mounted)_info('Błąd zapisu. Sprawdź stan w Managerze przed ponowieniem.',blad:true);}
    finally{if(mounted)setState(()=>wysylam=false);}
  }

  /// Poprawka numeru PO wysłaniu – Manager zmienia numer i nazwy plików.
  Future<void> _popraw() async {
    final c = TextEditingController(text: ostRej == 'NIEODCZYTANY' ? '' : ostRej);
    final nowy = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('Popraw numer rejestracyjny'),
              content: TextField(
                  controller: c,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                  decoration: const InputDecoration(labelText: 'Numer rejestracyjny')),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Anuluj')),
                FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Wyślij poprawkę')),
              ],
            ));
    final r = (nowy ?? '').replaceAll(RegExp(r'\s+'), '').toUpperCase();
    if (r.length < 3 || r == ostRej || ostId == null) return;
    setState(() => wysylam = true);
    final w = await sprawdzAwizacje(widget.cfg,r);
    if(w.sprawdzono&&!w.ma)gateAlarm();
    String? err;
    try{await Supabase.instance.client.from('renger_vehicles').update({'registration':r,'status':w.status,'payload':{'photo_captions':['przod','tyl'],'awizacja':w.awizacja}}).eq('id',ostId!).select('id').single();}
    catch(_){err='Nie zapisano poprawki';}
    if(!mounted)return;
    setState((){wysylam=false;});
    if (err == null) {
      ostWynik=w;
      setState(() => ostRej = r);
      _info('Poprawka wysłana: $r');
    } else {
      _info(err, blad: true);
    }
  }

  Future<void> _sprawdzRecznie() async {
    final r = normTablica(recznyNr.text);
    if (r.length < 3) return _info('Wpisz numer rejestracyjny.', blad: true);
    setState(() => sprawdzam = true);
    final w = await sprawdzAwizacje(widget.cfg, r);
    if(w.sprawdzono&&!w.ma)gateAlarm();
    if (!mounted) return;
    setState(() {
      sprawdzam = false;
      recznyWynik = w;
    });
  }

  @override
  void dispose() {
    recznyNr.dispose();
    super.dispose();
  }

  void _info(String t, {bool blad = false}) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t), backgroundColor: blad ? kRed : Colors.green.shade700));
  }

  Widget _mini(String sciezka, String podpis) => Expanded(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Stack(children: [
            Image.file(File(sciezka), height: 130, width: double.infinity, fit: BoxFit.cover),
            Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                    color: Colors.black54,
                    padding: const EdgeInsets.all(3),
                    child: Text(podpis, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)))),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('Zdjęcia pojazdów', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: kGreen)),
      Text('Zapis u Managera: „Zdjęcia ${dzienTxt(DateTime.now())}”', style: const TextStyle(color: Color(0xFFB7CBC4))),
      const SizedBox(height: 14),
      SizedBox(
          height: 110,
          child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kGreen, foregroundColor: const Color(0xFF00150C), elevation: 8, shadowColor: kGreen, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
              onPressed: wysylam || czytam || przod!=null ? null : _seria,
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                if (wysylam || czytam)
                  const SizedBox(width: 30, height: 30, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 3))
                else
                  const Icon(Icons.photo_camera, size: 40),
                const SizedBox(height: 6),
                Text(wysylam ? 'Kontrola…' : czytam ? 'Odczytuję numer…' : 'ZRÓB ZDJĘCIA  (przód → tył)',
                    style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
              ]))),
      const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('Aparat otworzy się 2 razy: PRZÓD, potem TYŁ. Po odczycie tablicy zdecydujesz o wysyłce.',
              style: TextStyle(fontSize: 12, color: const Color(0xFFB7CBC4)))),
      const SizedBox(height: 18),
      const Text('Sprawdź awizację bez zdjęć', style: TextStyle(fontWeight: FontWeight.w800, color: kGreen)),
      const SizedBox(height: 6),
      Row(children: [
        Expanded(
            child: TextField(
                controller: recznyNr,
                textCapitalization: TextCapitalization.characters,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                decoration: const InputDecoration(labelText: 'Numer rejestracyjny'),
                onSubmitted: (_) => _sprawdzRecznie())),
        const SizedBox(width: 8),
        SizedBox(
            height: 56,
            child: FilledButton(
                onPressed: sprawdzam ? null : _sprawdzRecznie,
                child: sprawdzam ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3)) : const Text('Sprawdź'))),
      ]),
      if (recznyWynik != null) ...[const SizedBox(height: 10), AwizacjaKarta(recznyWynik!)],
      if (przod != null && tyl != null && !wysylam && !czytam) ...[
        const SizedBox(height: 16),
        const Text('Nie wysłano – czeka na ponowienie', style: TextStyle(fontWeight: FontWeight.w800, color: kGreen)),
        const SizedBox(height: 6),
        Row(children: [_mini(przod!, 'PRZÓD'), const SizedBox(width: 8), _mini(tyl!, 'TYŁ')]),
        const SizedBox(height: 8),
        SizedBox(height: 50, child: FilledButton.icon(style: FilledButton.styleFrom(backgroundColor: kOrange), onPressed: _wyslij, icon: const Icon(Icons.refresh), label: const Text('Sprawdź i wybierz wysyłkę'))),
      ],
      if (ostId != null) ...[
        const SizedBox(height: 18),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const Icon(Icons.check_circle, color: Colors.green),
                const SizedBox(width: 6),
                Text('Wysłano ${ostCzas != null ? '${two(ostCzas!.hour)}:${two(ostCzas!.minute)}' : ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
              ]),
              const SizedBox(height: 6),
              Text(ostRej ?? '', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, letterSpacing: 1, color: ostRej == 'NIEODCZYTANY' ? kRed : const Color(0xFF00150C))),
              if (ostWynik != null) ...[const SizedBox(height: 8), AwizacjaKarta(ostWynik!)],
              const SizedBox(height: 8),
              Row(children: [_mini(ostPrzod!, 'PRZÓD'), const SizedBox(width: 8), _mini(ostTyl!, 'TYŁ')]),
              const SizedBox(height: 8),
              OutlinedButton.icon(onPressed: wysylam ? null : _popraw, icon: const Icon(Icons.edit), label: const Text('Popraw numer')),
            ]),
          ),
        ),
      ],
    ]);
  }
}

// ---------------- 2. zgłoszenia: zdjęcie + opis ----------------
class ZgloszeniePage extends StatefulWidget {
  final Cfg cfg;
  const ZgloszeniePage({super.key, required this.cfg});
  @override
  State<ZgloszeniePage> createState() => _ZgloszeniePageState();
}

class _ZgloszeniePageState extends State<ZgloszeniePage> {
  final opis = TextEditingController();
  String? zdjecie;
  bool wysylam = false;

  Future<void> _zrob() async {
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1600, maxHeight: 1600, imageQuality: 85);
      if (x != null) setState(() => zdjecie = x.path);
    } catch (e) {
      _info('Aparat niedostępny: $e', blad: true);
    }
  }

  Future<void> _wyslij() async {
    if (!widget.cfg.gotowe) return _info('Najpierw uzupełnij Ustawienia (zębatka u góry).', blad: true);
    if (zdjecie == null) return _info('Zrób zdjęcie.', blad: true);
    if (opis.text.trim().length < 3) return _info('Wpisz opis.', blad: true);
    setState(() => wysylam = true);
    final t = DateTime.now();
    final dane = {'typ': 'zdarzenie', 'id': noweId(), 'rodzaj': 'Zgłoszenie', 'priorytet': 'Normalne', 'opis': opis.text.trim(), 'czas': czas(t), 'nazwa': widget.cfg.nazwa};
    String? syncError;
    try {
      await zapiszZgloszenieDoSupabase(cfg: widget.cfg, dane: dane, photoPath: zdjecie);
    } catch (e) { syncError = e.toString(); }
    final mailError = syncError == null ? await wyslij(widget.cfg, '[SK-ZDARZENIE] Zgłoszenie ${dzienTxt(t)} ${two(t.hour)}:${two(t.minute)}',
        'Zgłoszenie od ochrony\\n${dzienTxt(t)} ${two(t.hour)}:${two(t.minute)}\\n\\n${opis.text.trim()}', dane, [zdjecie!], 'zgloszenie',
        etykiety: ['zdjęcie']) : null;
    if (!mounted) return;
    setState(() => wysylam = false);
    if (syncError == null) {
      _info(mailError == null ? 'Zgłoszenie zapisane w Managerze i wysłane e-mailem.' : 'Zgłoszenie zapisane w Managerze. E-mail dodatkowy nie został wysłany: $mailError');
      setState(() { opis.clear(); zdjecie = null; });
    } else {
      _info('Nie zapisano zgłoszenia w Managerze: $syncError', blad: true);
    }
  }

  void _info(String t, {bool blad = false}) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t), backgroundColor: blad ? kRed : Colors.green.shade700));

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Zgłoszenie zdarzenia', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: kGreen)),
        const Text('Zdjęcie i opis – trafia od razu do Managera.', style: TextStyle(color: const Color(0xFFB7CBC4))),
        const SizedBox(height: 12),
        InkWell(
          onTap: wysylam ? null : _zrob,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            height: 220,
            decoration: BoxDecoration(
                border: Border.all(color: zdjecie == null ? kRed : Colors.green.shade600, width: 2),
                borderRadius: BorderRadius.circular(12),
                color: const Color(0xFFFFF4F4)),
            clipBehavior: Clip.antiAlias,
            child: zdjecie == null
                ? const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.photo_camera, size: 48, color: kGreen),
                    Text('ZDJĘCIE', style: TextStyle(fontWeight: FontWeight.w800, color: kGreen, fontSize: 17)),
                    Text('dotknij, aby zrobić', style: TextStyle(fontSize: 12, color: Colors.black54)),
                  ])
                : Stack(fit: StackFit.expand, children: [
                    Image.file(File(zdjecie!), fit: BoxFit.cover),
                    Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                            color: Colors.black54,
                            padding: const EdgeInsets.all(5),
                            child: const Text('Zdjęcie ✓  (dotknij, aby powtórzyć)',
                                textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)))),
                  ]),
          ),
        ),
        const SizedBox(height: 12),
        TextField(controller: opis, maxLines: 5, decoration: const InputDecoration(labelText: 'Opis – co się stało, gdzie, o której', alignLabelWithHint: true)),
        const SizedBox(height: 16),
        SizedBox(
            height: 54,
            child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: kGreen, foregroundColor: const Color(0xFF00150C), elevation: 6),
                onPressed: wysylam ? null : _wyslij,
                icon: wysylam ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.send),
                label: Text(wysylam ? 'Wysyłanie…' : 'Wyślij zgłoszenie', style: const TextStyle(fontSize: 17)))),
      ]);
}

// ---------------- 3. raporty: rodzaj, treść, załączniki (zdjęcie / PDF / Excel) ----------------
const rodzajeRaportu = ['Raport zmiany', 'Raport z obchodu', 'Inny raport'];

class RaportPage extends StatefulWidget {
  final Cfg cfg;
  const RaportPage({super.key, required this.cfg});
  @override
  State<RaportPage> createState() => _RaportPageState();
}

class _RaportPageState extends State<RaportPage> {
  String rodzaj = rodzajeRaportu.first;
  final tresc = TextEditingController();
  final pliki = <String>[]; // ścieżki
  final nazwy = <String>[]; // nazwy plików do wysłania
  bool wysylam = false;

  Future<void> _zdjecie() async {
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1600, maxHeight: 1600, imageQuality: 85);
      if (x == null) return;
      final t = DateTime.now();
      setState(() {
        pliki.add(x.path);
        nazwy.add('${two(t.hour)}-${two(t.minute)}-${two(t.second)} raport zdjęcie ${pliki.length}.jpg');
      });
    } catch (e) {
      _info('Aparat niedostępny: $e', blad: true);
    }
  }

  Future<void> _plik() async {
    try {
      final r = await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.custom,
          allowedExtensions: ['pdf', 'xlsx', 'xls', 'csv', 'doc', 'docx', 'jpg', 'jpeg', 'png', 'txt']);
      if (r == null) return;
      setState(() {
        for (final f in r.files) {
          if (f.path == null || pliki.length >= 5) continue;
          pliki.add(f.path!);
          nazwy.add(f.name);
        }
      });
    } catch (e) {
      _info('Nie udało się wybrać pliku: $e', blad: true);
    }
  }

  Future<void> _wyslij() async {
    if (!widget.cfg.gotowe) return _info('Najpierw uzupełnij Ustawienia (zębatka u góry).', blad: true);
    if (tresc.text.trim().length < 3 && pliki.isEmpty) return _info('Wpisz treść raportu albo dołącz plik.', blad: true);
    var rozmiar = 0;
    for (final p in pliki) {
      rozmiar += File(p).lengthSync();
    }
    if (rozmiar > 15 * 1024 * 1024) return _info('Pliki razem mogą mieć najwyżej 15 MB.', blad: true);
    setState(() => wysylam = true);
    final t = DateTime.now();
    final dane = {'typ': 'raport', 'id': noweId(), 'rodzaj': rodzaj, 'tresc': tresc.text.trim(), 'czas': czas(t), 'nazwa': widget.cfg.nazwa, 'pliki': nazwy};
    String? syncError;
    try { await zapiszRaportDoSupabase(cfg: widget.cfg, dane: dane); } catch (e) { syncError = e.toString(); }
    final mailError = syncError == null ? await wyslij(widget.cfg, '[SK-RAPORT] $rodzaj ${dzienTxt(t)}',
        '$rodzaj\\n${dzienTxt(t)} ${two(t.hour)}:${two(t.minute)}\\n\\n${tresc.text.trim()}', dane, List.of(pliki), 'raport', etykiety: List.of(nazwy)) : null;
    if (!mounted) return;
    setState(() => wysylam = false);
    if (syncError == null) {
      _info(mailError == null ? 'Raport zapisany w Managerze i wysłany e-mailem.' : 'Raport zapisany w Managerze. E-mail dodatkowy nie został wysłany: $mailError');
      setState(() { tresc.clear(); pliki.clear(); nazwy.clear(); });
    } else {
      _info('Nie zapisano raportu w Managerze: $syncError', blad: true);
    }
  }

  void _info(String t, {bool blad = false}) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t), backgroundColor: blad ? kRed : Colors.green.shade700));

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Raporty', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: kGreen)),
        const Text('Raport trafia do Managera. Można dołączyć zdjęcie albo plik (PDF, Excel – np. z roggera).', style: TextStyle(color: Colors.black54)),
        const SizedBox(height: 14),
        DropdownButtonFormField<String>(
            value: rodzaj,
            decoration: const InputDecoration(labelText: 'Rodzaj raportu'),
            items: [for (final r in rodzajeRaportu) DropdownMenuItem(value: r, child: Text(r))],
            onChanged: (v) => setState(() => rodzaj = v ?? rodzaj)),
        const SizedBox(height: 12),
        TextField(controller: tresc, maxLines: 7, decoration: const InputDecoration(labelText: 'Treść raportu', alignLabelWithHint: true)),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
              child: OutlinedButton.icon(
                  onPressed: wysylam || pliki.length >= 5 ? null : _zdjecie, icon: const Icon(Icons.photo_camera), label: const Text('Zdjęcie'))),
          const SizedBox(width: 8),
          Expanded(
              child: OutlinedButton.icon(
                  onPressed: wysylam || pliki.length >= 5 ? null : _plik, icon: const Icon(Icons.attach_file), label: const Text('Plik PDF / Excel'))),
        ]),
        for (var i = 0; i < nazwy.length; i++)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(nazwy[i].toLowerCase().endsWith('.pdf')
                ? Icons.picture_as_pdf
                : RegExp(r'\.(xlsx?|csv)$').hasMatch(nazwy[i].toLowerCase())
                    ? Icons.table_chart
                    : Icons.image),
            title: Text(nazwy[i], overflow: TextOverflow.ellipsis),
            trailing: IconButton(
                icon: const Icon(Icons.close, color: kRed),
                onPressed: () => setState(() {
                      pliki.removeAt(i);
                      nazwy.removeAt(i);
                    })),
          ),
        const SizedBox(height: 16),
        SizedBox(
            height: 54,
            child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: kRed),
                onPressed: wysylam ? null : _wyslij,
                icon: wysylam ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.send),
                label: Text(wysylam ? 'Wysyłanie…' : 'Wyślij raport', style: const TextStyle(fontSize: 17)))),
      ]);
}

// ---------------- ustawienia ----------------
class Ustawienia extends StatefulWidget {
  final Cfg cfg;
  const Ustawienia({super.key, required this.cfg});
  @override
  State<Ustawienia> createState() => _UstawieniaState();
}

class _UstawieniaState extends State<Ustawienia> {
  late final email = TextEditingController(text: widget.cfg.email);
  late final haslo = TextEditingController(text: widget.cfg.haslo);
  late final manager = TextEditingController(text: widget.cfg.manager);
  late final nazwa = TextEditingController(text: widget.cfg.nazwa);
  late final supabaseEmail = TextEditingController(text: widget.cfg.supabaseEmail);
  late final supabasePassword = TextEditingController(text: widget.cfg.supabasePassword);
  late final licenseKey = TextEditingController(text: widget.cfg.licenseKey);
  bool pokaz = false, pokazSupabase = false;

  Future<void> _zapisz() async {
    if (!email.text.contains('@') || haslo.text.trim().isEmpty || !manager.text.contains('@')) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Uzupełnij e-mail, hasło aplikacji i e-mail Managera.'), backgroundColor: kRed));
      return;
    }
    if (!supabaseEmail.text.trim().contains('@') || supabasePassword.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Uzupełnij e-mail i hasło konta synchronizacji Supabase.'), backgroundColor: kRed));
      return;
    }
    widget.cfg
      ..email = email.text
      ..haslo = haslo.text
      ..manager = manager.text
      ..nazwa = nazwa.text
      ..supabaseEmail = supabaseEmail.text
      ..supabasePassword = supabasePassword.text
      ..licenseKey = licenseKey.text.trim().toUpperCase();
    await widget.cfg.zapisz();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(backgroundColor: kBg, foregroundColor: Colors.white, title: const Text('Ustawienia'), leading: const BackButton(color: kGreen)),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          TextField(controller: nazwa, decoration: const InputDecoration(labelText: 'Nazwa telefonu, np. Ochrona – brama 1')),
          const SizedBox(height: 12),
          TextField(
              controller: email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Gmail ochrony (z tego konta idą zdjęcia, zgłoszenia i raporty)')),
          const SizedBox(height: 12),
          TextField(
              controller: haslo,
              obscureText: !pokaz,
              decoration: InputDecoration(
                  labelText: 'Hasło aplikacji Google (16 znaków)',
                  suffixIcon: IconButton(icon: Icon(pokaz ? Icons.visibility_off : Icons.visibility), onPressed: () => setState(() => pokaz = !pokaz)))),
          const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('Konto Google → Bezpieczeństwo → Weryfikacja dwuetapowa → Hasła aplikacji.',
                  style: TextStyle(fontSize: 12, color: Colors.black54))),
          const SizedBox(height: 12),
          TextField(controller: manager, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'E-mail Managera (Adam)')),
          const SizedBox(height: 18),
          const Text('SYNCHRONIZACJA Z RENGER MANAGER', style: TextStyle(color: kGreen, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          TextField(controller: supabaseEmail, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'E-mail konta urządzenia Supabase')),
          const SizedBox(height: 10),
          TextField(controller: supabasePassword, obscureText: !pokazSupabase, decoration: InputDecoration(labelText: 'Hasło konta urządzenia Supabase', suffixIcon: IconButton(icon: Icon(pokazSupabase ? Icons.visibility_off : Icons.visibility), onPressed: () => setState(() => pokazSupabase = !pokazSupabase)))),
          const Padding(padding: EdgeInsets.only(top: 5), child: Text('Użyj konta pracownika przypisanego do firmy. Nie używaj konta super_admin na telefonie.', style: TextStyle(fontSize: 12, color: Colors.black54))),
          const SizedBox(height: 12),
          TextField(
            controller: licenseKey,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'CD-KEY licencji RENGER (12 miesięcy)', hintText: 'RNG-XXXX-XXXX-XXXX-XXXX'),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 5),
            child: Text('Jedna licencja obsługuje jeden telefon. Stary system RENGER pozostaje aktywny bez nowego klucza.', style: TextStyle(fontSize: 12, color: Colors.black54)),
          ),
          const SizedBox(height: 20),
          SizedBox(height: 50, child: FilledButton(style: FilledButton.styleFrom(backgroundColor: kGreen, foregroundColor: const Color(0xFF00150C)), onPressed: _zapisz, child: const Text('Zapisz', style: TextStyle(fontWeight: FontWeight.w900)))),
        ]),
      );
}

// ---------------- 4. patrol NFC (rogger) ----------------
// Telefon zastępuje czytnik rogger: punkty kontrolne to naklejki NFC (zapamiętujemy ich numer UID).
// Gotowy patrol idzie do Managera jako [RENGER-PATROL] – Adam widzi go w zakładce 🚶 Patrole.
class Punkt {
  final String uid, nazwa;
  Punkt(this.uid, this.nazwa);
  Map<String, dynamic> toJson() => {'uid': uid, 'nazwa': nazwa};
}

class PatrolPage extends StatefulWidget {
  final Cfg cfg;
  final bool aktywna;
  const PatrolPage({super.key, required this.cfg, required this.aktywna});
  @override
  State<PatrolPage> createState() => _PatrolPageState();
}

class _PatrolPageState extends State<PatrolPage> with WidgetsBindingObserver {
  SharedPreferences? _p;
  List<Punkt> punkty = [];
  Map<String, dynamic>? biezacy; // {id, start, odczyty: [{uid, nazwa, czas}]}
  List<Map<String, dynamic>> kolejka = [], historia = [];
  String pin = '', blad = '';
  late final ochroniarz = TextEditingController();
  bool nfcJest = true, sesja = false, wysylam = false, dodawanie = false;
  String? komunikat;
  Color komKolor = Colors.green.shade700;
  String _ostUid = '';
  DateTime _ostCzas = DateTime(2000);
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wczytaj();
    _retry = Timer.periodic(const Duration(seconds: 60), (_) => _wyslijKolejke());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    _stop();
    super.dispose();
  }

  @override
  void didUpdateWidget(PatrolPage old) {
    super.didUpdateWidget(old);
    if (widget.aktywna && !old.aktywna) _start();
    if (!widget.aktywna && old.aktywna) _stop();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed && widget.aktywna) {
      sesja = false;
      _start();
      _wyslijKolejke();
    } else if (s == AppLifecycleState.paused) {
      _stop();
    }
  }

  // ---------- dane ----------
  List<Map<String, dynamic>> _lista(String k) {
    try {
      return (jsonDecode(_p?.getString(k) ?? '[]') as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _wczytaj() async {
    _p = await SharedPreferences.getInstance();
    final b = _p!.getString('pat_biezacy');
    setState(() {
      punkty = _lista('pat_punkty').map((m) => Punkt('${m['uid']}', '${m['nazwa']}')).toList();
      kolejka = _lista('pat_kolejka');
      historia = _lista('pat_historia');
      biezacy = b == null ? null : Map<String, dynamic>.from(jsonDecode(b) as Map);
      pin = _p!.getString('pat_pin') ?? '';
      ochroniarz.text = _p!.getString('pat_ochroniarz') ?? '';
    });
    if (widget.aktywna) _start();
    _wyslijKolejke();
  }

  Future<void> _zapisz() async {
    final p = _p ?? await SharedPreferences.getInstance();
    await p.setString('pat_punkty', jsonEncode([for (final x in punkty) x.toJson()]));
    await p.setString('pat_kolejka', jsonEncode(kolejka));
    await p.setString('pat_historia', jsonEncode(historia.take(30).toList()));
    await p.setString('pat_pin', pin);
    if (biezacy == null) {
      await p.remove('pat_biezacy');
    } else {
      await p.setString('pat_biezacy', jsonEncode(biezacy));
    }
  }

  List<Map<String, dynamic>> get _odczyty =>
      biezacy == null ? [] : (biezacy!['odczyty'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  String? _godzina(String uid) {
    for (final o in _odczyty) {
      if (o['uid'] == uid) return '${o['czas']}'.substring(11, 16);
    }
    return null;
  }

  int get _odbite => punkty.where((x) => _godzina(x.uid) != null).length;

  // ---------- NFC ----------
  Future<void> _start() async {
    if (sesja || !widget.aktywna) return;
    bool ok = false;
    try {
      ok = await NfcManager.instance.checkAvailability() == NfcAvailability.enabled;
    } catch (_) {}
    if (!mounted) return;
    setState(() => nfcJest = ok);
    if (!ok) return;
    sesja = true;
    try {
      NfcManager.instance.startSession(
          pollingOptions: {NfcPollingOption.iso14443, NfcPollingOption.iso15693, NfcPollingOption.iso18092},
          onDiscovered: (NfcTag tag) async {
        final uid = _uid(tag);
        if (uid != null && mounted) _odczyt(uid);
      });
    } catch (_) {
      sesja = false;
    }
  }

  Future<void> _stop() async {
    if (!sesja) return;
    sesja = false;
    try {
      await NfcManager.instance.stopSession();
    } catch (_) {}
  }

  String? _uid(NfcTag tag) {
    final id = NfcTagAndroid.from(tag)?.id;
    if (id == null || id.isEmpty) return null;
    return id.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
  }

  void _pokaz(String t, Color k) {
    setState(() {
      komunikat = t;
      komKolor = k;
    });
    Future.delayed(const Duration(seconds: 4), () {
      if (mounted && komunikat == t) setState(() => komunikat = null);
    });
  }

  Future<void> _odczyt(String uid) async {
    final teraz = DateTime.now();
    if (uid == _ostUid && teraz.difference(_ostCzas).inSeconds < 3) return; // telefon trzymany przy naklejce
    _ostUid = uid;
    _ostCzas = teraz;

    if (dodawanie) {
      setState(() => dodawanie = false);
      final stary = punkty.where((x) => x.uid == uid).map((x) => x.nazwa).firstOrNull ?? '';
      final n = await _pytaj('Nazwa punktu (naklejka $uid)', stary);
      if (n != null && n.isNotEmpty) {
        setState(() => punkty = [...punkty.where((x) => x.uid != uid), Punkt(uid, n)]);
        await _zapisz();
        _pokaz('Dodano punkt: $n', Colors.green.shade700);
      }
      return;
    }

    final znany = punkty.where((x) => x.uid == uid).firstOrNull;
    final nazwa = znany?.nazwa ?? 'Nieznany punkt ($uid)';
    biezacy ??= {'id': noweId(), 'start': czas(teraz), 'odczyty': []};
    if (_godzina(uid) != null) {
      HapticFeedback.mediumImpact();
      _pokaz('Już odbity: $nazwa', kOrange);
      return;
    }
    (biezacy!['odczyty'] as List).add({'uid': uid, 'nazwa': nazwa, 'czas': czas(teraz)});
    await _zapisz();
    HapticFeedback.heavyImpact();
    SystemSound.play(SystemSoundType.click);
    _pokaz('✓ $nazwa  ${two(teraz.hour)}:${two(teraz.minute)}', znany != null ? Colors.green.shade700 : kOrange);
    if (punkty.isNotEmpty && _odbite == punkty.length) {
      await Future.delayed(const Duration(milliseconds: 800));
      await _zakoncz(auto: true);
    }
  }

  // ---------- patrol ----------
  Future<void> _przycisk() async {
    if (biezacy == null) {
      if (punkty.isEmpty) return _pokaz('Administrator musi najpierw dodać punkty kontrolne.', kRed);
      setState(() => biezacy = {'id': noweId(), 'start': czas(DateTime.now()), 'odczyty': []});
      await _zapisz();
      return _pokaz('Patrol rozpoczęty – przykładaj telefon do punktów.', kRed);
    }
    final brak = punkty.length - _odbite;
    if (brak > 0) {
      final tak = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                title: const Text('Zakończyć patrol?'),
                content: Text('Brakuje $brak z ${punkty.length} punktów. Manager dostanie raport z brakami.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Wróć')),
                  FilledButton(style: FilledButton.styleFrom(backgroundColor: kGreen, foregroundColor: const Color(0xFF00150C)), onPressed: () => Navigator.pop(c, true), child: const Text('Zakończ i wyślij')),
                ],
              ));
      if (tak != true) return;
    }
    await _zakoncz(auto: false);
  }

  Future<void> _zakoncz({required bool auto}) async {
    final b = biezacy;
    if (b == null) return;
    final od = _odczyty;
    final braki = [for (final x in punkty) if (!od.any((o) => o['uid'] == x.uid)) x.nazwa];
    final kto = ochroniarz.text.trim();
    final Map<String, dynamic> dane = {
      'typ': 'patrol', 'id': b['id'], 'czas': b['start'], 'koniec': czas(DateTime.now()),
      'nazwa': kto.isEmpty ? widget.cfg.nazwa : (widget.cfg.nazwa.isEmpty ? kto : '$kto (${widget.cfg.nazwa})'),
      'obiekt': 'RengerNFCpatrol', 'wszystkie': punkty.length,
      'punkty': [for (final o in od) {'godzina': o['czas'], 'nazwa': o['nazwa'], 'uid': o['uid']}],
      'braki': braki,
    };
    setState(() {
      kolejka.add(dane);
      historia.insert(0, <String, dynamic>{'id': b['id'], 'start': b['start'], 'koniec': dane['koniec'], 'odbite': od.length, 'wszystkie': punkty.length, 'wyslany': false});
      biezacy = null;
    });
    await _zapisz();
    _pokaz(auto ? 'Komplet punktów – patrol wysłany do Managera' : 'Patrol zakończony – wysyłam do Managera', Colors.green.shade700);
    _wyslijKolejke();
  }

  String _tekst(Map<String, dynamic> d) {
    final b = StringBuffer()
      ..writeln('RAPORT Z OBCHODU (patrol NFC)')
      ..writeln('Ochroniarz: ${d['nazwa']}')
      ..writeln('Start: ${d['czas']}   Koniec: ${d['koniec']}')
      ..writeln('Odbite: ${(d['punkty'] as List).length} / ${d['wszystkie']}')
      ..writeln();
    for (final p in d['punkty'] as List) {
      b.writeln('  ${'${p['godzina']}'.substring(11)}  ${p['nazwa']}');
    }
    final br = d['braki'] as List;
    b.writeln(br.isEmpty ? '\nWszystkie punkty odbite.' : '\nBRAKUJĄCE PUNKTY: ${br.join(', ')}');
    return b.toString();
  }

  Future<void> _wyslijKolejke() async {
    if (wysylam || kolejka.isEmpty || !widget.cfg.gotowe) return;
    setState(() => wysylam = true);
    for (final d in List.of(kolejka)) {
      final st = '${d['czas']}';
      final temat = '[RENGER-PATROL] Patrol ${st.substring(8, 10)}.${st.substring(5, 7)} ${st.substring(11, 16)} – ${d['nazwa']} – '
          '${(d['punkty'] as List).length}/${d['wszystkie']} – ${(d['braki'] as List).isEmpty ? 'KOMPLET' : 'BRAKI'}';
      try {
        await zapiszPatrolDoSupabase(cfg: widget.cfg, dane: d);
      } catch (e) {
        if (!mounted) return;
        setState(() => blad = 'Supabase: $e');
        break;
      }
      final err = await wyslij(widget.cfg, temat, _tekst(d), d, [], 'patrol');
      if (!mounted) return;
      if (err != null) {
        setState(() => blad = 'Patrol zapisany w Managerze; e-mail dodatkowy: $err');
        break;
      }
      setState(() {
        blad = '';
        kolejka.removeWhere((x) => x['id'] == d['id']);
        for (final h in historia) {
          if (h['id'] == d['id']) h['wyslany'] = true;
        }
      });
      await _zapisz();
    }
    if (mounted) setState(() => wysylam = false);
  }

  // ---------- administrator ----------
  Future<String?> _pytaj(String tytul, String start, {bool liczby = false}) {
    final c = TextEditingController(text: start);
    return showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: Text(tytul),
              content: TextField(
                  controller: c,
                  autofocus: true,
                  obscureText: liczby,
                  keyboardType: liczby ? TextInputType.number : TextInputType.text,
                  textCapitalization: TextCapitalization.sentences),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Anuluj')),
                FilledButton(style: FilledButton.styleFrom(backgroundColor: kGreen, foregroundColor: const Color(0xFF00150C)), onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('OK')),
              ],
            ));
  }

  Future<void> _komendant() async {
    if (pin.isNotEmpty) {
      final w = await _pytaj('PIN administratora', '', liczby: true);
      if (w == null) return;
      if (w != pin) return _pokaz('Zły PIN', kRed);
    }
    if (!mounted) return;
    final wybor = await showModalBottomSheet<int>(
        context: context,
        builder: (c) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              const ListTile(title: Text('Panel administratora', style: TextStyle(fontWeight: FontWeight.w800, color: kGreen))),
              ListTile(leading: const Icon(Icons.add_location_alt), title: const Text('Dodaj punkt kontrolny (przyłóż naklejkę NFC)'), onTap: () => Navigator.pop(c, 0)),
              ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Usuń punkt kontrolny'), onTap: () => Navigator.pop(c, 1)),
              ListTile(leading: const Icon(Icons.pin), title: Text(pin.isEmpty ? 'Ustaw PIN administratora' : 'Zmień PIN administratora'), onTap: () => Navigator.pop(c, 2)),
              ListTile(leading: const Icon(Icons.cancel_outlined), title: const Text('Anuluj bieżący patrol (bez wysyłania)'), onTap: () => Navigator.pop(c, 3)),
            ])));
    if (!mounted || wybor == null) return;
    switch (wybor) {
      case 0:
        if (!nfcJest) return _pokaz('NFC jest wyłączone albo telefon go nie ma.', kRed);
        setState(() => dodawanie = true);
        _pokaz('Przyłóż telefon do naklejki NFC nowego punktu…', kRed);
      case 1:
        final i = await showDialog<int>(
            context: context,
            builder: (c) => SimpleDialog(title: const Text('Usuń punkt'), children: [
                  for (var k = 0; k < punkty.length; k++) SimpleDialogOption(onPressed: () => Navigator.pop(c, k), child: Text(punkty[k].nazwa)),
                ]));
        if (i != null) {
          setState(() => punkty = [...punkty]..removeAt(i));
          await _zapisz();
        }
      case 2:
        final n = await _pytaj('Nowy PIN (puste = bez PIN-u)', '', liczby: true);
        if (n != null) {
          pin = n;
          await _zapisz();
          _pokaz(n.isEmpty ? 'PIN wyłączony' : 'PIN zapisany', Colors.green.shade700);
        }
      case 3:
        setState(() => biezacy = null);
        await _zapisz();
    }
  }

  // ---------- widok ----------
  @override
  Widget build(BuildContext context) {
    final b = biezacy;
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('Patrol NFC', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: kGreen)),
      const Text('Przyłóż telefon do punktu kontrolnego – pierwszy odczyt sam rozpoczyna patrol. Komplet punktów = automatyczna wysyłka do Managera.',
          style: TextStyle(color: Colors.black54)),
      const SizedBox(height: 10),
      if (!nfcJest)
        Card(
            color: const Color(0xFFFDE8E8),
            child: ListTile(
                leading: const Icon(Icons.nfc, color: kRed),
                title: const Text('NFC wyłączone'),
                subtitle: const Text('Włącz NFC w ustawieniach telefonu i wróć do tej zakładki.'),
                trailing: TextButton(onPressed: () { sesja = false; _start(); }, child: const Text('Sprawdź')))),
      if (komunikat != null)
        Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(color: komKolor, borderRadius: BorderRadius.circular(12)),
            child: Text(komunikat!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800))),
      TextField(
          controller: ochroniarz,
          decoration: const InputDecoration(labelText: 'Ochroniarz na zmianie (imię i nazwisko)'),
          onChanged: (v) => _p?.setString('pat_ochroniarz', v.trim())),
      const SizedBox(height: 12),
      Card(
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(b == null ? 'Brak aktywnego patrolu' : 'Patrol w toku od ${'${b['start']}'.substring(11, 16)}',
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(b == null ? '${punkty.length} punktów kontrolnych na obchodzie' : 'Odbite: $_odbite / ${punkty.length}'),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                    value: punkty.isEmpty ? 0 : _odbite / punkty.length, minHeight: 10, color: kOrange, backgroundColor: const Color(0xFF18352D),
                    borderRadius: BorderRadius.circular(5)),
                const SizedBox(height: 14),
                SizedBox(
                    width: double.infinity,
                    height: 56,
                    child: FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: const Color(0xFF00B85A), foregroundColor: Colors.white, elevation: 8, shadowColor: kGreen),
                        onPressed: _przycisk,
                        icon: Icon(b == null ? Icons.play_arrow : Icons.send),
                        label: Text(b == null ? 'Rozpocznij patrol' : 'Zakończ i wyślij do Managera', style: const TextStyle(fontSize: 17)))),
              ]))),
      const SizedBox(height: 14),
      const Text('Punkty kontrolne', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Colors.white)),
      if (punkty.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Brak punktów. Administrator → Dodaj punkt.', style: TextStyle(color: Colors.black54))),
      for (var i = 0; i < punkty.length; i++)
        ListTile(
            dense: true,
            leading: Icon(_godzina(punkty[i].uid) != null ? Icons.check_circle : Icons.radio_button_unchecked,
                color: _godzina(punkty[i].uid) != null ? Colors.green.shade700 : Colors.black26),
            title: Text('${i + 1}. ${punkty[i].nazwa}', style: const TextStyle(fontSize: 16)),
            trailing: Text(_godzina(punkty[i].uid) ?? '—', style: TextStyle(fontWeight: FontWeight.w700, color: _godzina(punkty[i].uid) != null ? Colors.green.shade700 : Colors.black38))),
      const SizedBox(height: 14),
      const Text('Ostatnie patrole', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Colors.white)),
      if (historia.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Jeszcze nie było patroli.', style: TextStyle(color: Colors.black54))),
      for (final h in historia.take(10))
        ListTile(
            dense: true,
            leading: const Icon(Icons.directions_walk),
            title: Text('${'${h['start']}'.substring(8, 10)}.${'${h['start']}'.substring(5, 7)}  ${'${h['start']}'.substring(11, 16)}–${'${h['koniec']}'.substring(11, 16)}   ${h['odbite']}/${h['wszystkie']}'),
            trailing: Text(h['wyslany'] == true ? 'wysłany ✓' : 'czeka',
                style: TextStyle(fontWeight: FontWeight.w700, color: h['wyslany'] == true ? Colors.green.shade700 : kOrange))),
      if (kolejka.isNotEmpty)
        Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(blad.isEmpty ? 'Wysyłanie: ${kolejka.length}…' : 'Czeka na wysłanie: ${kolejka.length} – $blad',
                style: const TextStyle(color: kRed))),
      const SizedBox(height: 16),
      OutlinedButton.icon(onPressed: _komendant, icon: const Icon(Icons.admin_panel_settings, color: kRed), label: const Text('Administrator – punkty kontrolne i PIN')),
    ]);
  }
}

void gateAlarm(){
  SystemSound.play(SystemSoundType.click);
  HapticFeedback.heavyImpact();
  Future.delayed(const Duration(milliseconds:260),(){SystemSound.play(SystemSoundType.click);HapticFeedback.vibrate();});
}

class GateInbox extends StatefulWidget {
  final Cfg cfg;
  const GateInbox({super.key,required this.cfg});
  @override State<GateInbox> createState()=>_GateInboxState();
}
class _GateInboxState extends State<GateInbox>{
  Timer? timer;
  List<Map<String,dynamic>> rows=[];
  Set<String>? known;
  String info='Łączenie…';
  bool busy=false,sound=true;
  @override void initState(){
    super.initState();
    timer=Timer.periodic(const Duration(seconds:15),(_)=>refresh());
    refresh();
  }
  @override void dispose(){timer?.cancel();super.dispose();}
  Future<void> refresh() async{
    if(busy||!mounted||WidgetsBinding.instance.lifecycleState==AppLifecycleState.paused)return;
    busy=true;
    try{
      if(widget.cfg.supabaseEmail.isEmpty)throw Exception();
      await zalogujUrzadzenie(widget.cfg);
      final now=DateTime.now();
      final date=now.toIso8601String().substring(0,10);
      final result=await Supabase.instance.client.from('renger_awizacje').select('id,nr,osoby,firma,tablice,status,temat,zrodlo,wazna_od,wazna_do').lte('wazna_od',date).gte('wazna_do',date).order('created_at',ascending:false).limit(300).timeout(const Duration(seconds:12));
      if(!mounted)return;
      final data=List<Map<String,dynamic>>.from(result);
      final ids=data.map((a)=>a['id'].toString()).toSet();
      if(known!=null&&ids.difference(known!).isNotEmpty){
        if(sound)gateAlarm();
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Nowa awizacja • otwórz zakładkę Awizacje')));
      }
      known=ids;
      setState((){rows=data;info='Renger Manager • ${two(now.hour)}:${two(now.minute)} • co 15 s';});
    }catch(_){if(mounted)setState((){info='Brak synchronizacji. Sprawdź konto i sieć.';rows=[];});}
    finally{busy=false;}
  }
  Future<void> change(Map<String,dynamic> a,String next)async{
    final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:Text('Potwierdź: $next'),content:Text('${a["osoby"]} • ${a["tablice"]}'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Wróć')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Potwierdź'))]));
    if(yes!=true||!mounted)return;
    try{
      await Supabase.instance.client.rpc('renger_gate_change',params:{'aid':a['id'],'previous':a['status'],'next_state':next});
    }catch(_){if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Nie zmieniono statusu. Sprawdź dostęp i bieżący stan.')));}
    await refresh();
  }
  @override Widget build(BuildContext context)=>ListView(padding:const EdgeInsets.all(14),children:[
    ListTile(title:const Text('Awizacje na dziś'),subtitle:Text(info),trailing:IconButton(onPressed:refresh,icon:const Icon(Icons.sync))),
    SwitchListTile(title:const Text('Sygnał nowej awizacji'),value:sound,onChanged:(v)=>setState(()=>sound=v)),
    for(final a in rows)Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text((a['tablice'] as List).join(' • '),style:const TextStyle(color:kGreen,fontSize:21,fontWeight:FontWeight.bold)),
      Text('${a["osoby"]??""} • ${a["firma"]??""}'),
      Text('${a["temat"]??""} • ${a["status"]}'),
      Text('${a["zrodlo"]??""}'),
      Wrap(children:[
        if(['oczekuje','zatwierdzona'].contains(a['status']))...[
          FilledButton(onPressed:()=>change(a,'na terenie'),child:const Text('Potwierdź wjazd')),
          TextButton(onPressed:()=>change(a,'odrzucona'),child:const Text('Odrzuć'))],
        if(a['status']=='na terenie')FilledButton(onPressed:()=>change(a,'wyjazd'),child:const Text('Potwierdź wyjazd'))
      ])
    ])))
  ]);
}
