import 'dart:convert';

import 'package:crypto/crypto.dart' show md5;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../providers/database_providers.dart' show sharedPreferencesProvider;

/// One item of the idle-screen loop.
class KioskMedia {
  /// `image` or `video`.
  final String type;
  final String url;

  /// How long an image stays up. A video plays to its end.
  final int durationSeconds;

  const KioskMedia({
    required this.type,
    required this.url,
    this.durationSeconds = 8,
  });

  Map<String, dynamic> toJson() =>
      {'type': type, 'url': url, 'durationSeconds': durationSeconds};

  factory KioskMedia.fromJson(Map<String, dynamic> j) => KioskMedia(
        type: j['type'] == 'video' ? 'video' : 'image',
        url: (j['url'] as String?) ?? '',
        durationSeconds: (j['durationSeconds'] as num?)?.toInt() ?? 8,
      );
}

/// How every kiosk paired with this till behaves and looks.
///
/// Kept on the till, served by `GET /kiosk/v1/config`, so a kiosk holds only
/// its till address, its token and its hardware. It moves to the back office
/// later (docs/KIOSK_API.md §4.3); until then the Devices screen edits it.
class KioskProfile {
  /// Kiosk ordering switched on. Off = every kiosk shows "closed".
  final bool enabled;

  /// `DINE_IN` and/or `TAKE_AWAY`. One entry = the kiosk skips the question.
  final List<String> orderTypes;
  final bool askCustomerName;
  final bool askTableTag;
  final bool allowLineNotes;

  /// Null = no ceiling.
  final double? maxOrderAmount;
  final int maxLines;
  final int maxQuantityPerLine;

  final int idleTimeoutSeconds;
  final int idleWarningSeconds;
  final int thanksSeconds;

  final String defaultLanguage;
  final List<String> languages;

  /// Per-language texts: `{'fr': 'Bienvenue', 'ar': 'مرحبا'}`. A language
  /// left out falls back to the kiosk's own translation.
  final Map<String, String> welcomeText;
  final Map<String, String> thanksText;
  final Map<String, String> ticketFooter;

  /// `#RRGGBB`.
  final String primaryColor;

  /// `light` or `dark`.
  final String themeMode;

  /// `large` (photo cards) or `compact` (more per screen).
  final String productCardStyle;

  /// `side` (rail on the left) or `top` (chips above the grid).
  final String categoryLayout;
  final bool showDescriptions;
  final bool showPrepTime;

  final List<KioskMedia> media;

  final bool printCustomerTicket;

  const KioskProfile({
    this.enabled = false,
    this.orderTypes = const ['DINE_IN', 'TAKE_AWAY'],
    this.askCustomerName = false,
    this.askTableTag = false,
    this.allowLineNotes = false,
    this.maxOrderAmount,
    this.maxLines = 40,
    this.maxQuantityPerLine = 20,
    this.idleTimeoutSeconds = 90,
    this.idleWarningSeconds = 20,
    this.thanksSeconds = 8,
    this.defaultLanguage = 'fr',
    this.languages = const ['fr', 'ar', 'en'],
    this.welcomeText = const {},
    this.thanksText = const {},
    this.ticketFooter = const {},
    this.primaryColor = '#E63946',
    this.themeMode = 'light',
    this.productCardStyle = 'large',
    this.categoryLayout = 'side',
    this.showDescriptions = true,
    this.showPrepTime = false,
    this.media = const [],
    this.printCustomerTicket = true,
  });

  static const allOrderTypes = ['DINE_IN', 'TAKE_AWAY'];
  static const allLanguages = ['fr', 'ar', 'en'];

  KioskProfile copyWith({
    bool? enabled,
    List<String>? orderTypes,
    bool? askCustomerName,
    bool? askTableTag,
    bool? allowLineNotes,
    double? Function()? maxOrderAmount,
    int? maxLines,
    int? maxQuantityPerLine,
    int? idleTimeoutSeconds,
    int? idleWarningSeconds,
    int? thanksSeconds,
    String? defaultLanguage,
    List<String>? languages,
    Map<String, String>? welcomeText,
    Map<String, String>? thanksText,
    Map<String, String>? ticketFooter,
    String? primaryColor,
    String? themeMode,
    String? productCardStyle,
    String? categoryLayout,
    bool? showDescriptions,
    bool? showPrepTime,
    List<KioskMedia>? media,
    bool? printCustomerTicket,
  }) =>
      KioskProfile(
        enabled: enabled ?? this.enabled,
        orderTypes: orderTypes ?? this.orderTypes,
        askCustomerName: askCustomerName ?? this.askCustomerName,
        askTableTag: askTableTag ?? this.askTableTag,
        allowLineNotes: allowLineNotes ?? this.allowLineNotes,
        maxOrderAmount:
            maxOrderAmount != null ? maxOrderAmount() : this.maxOrderAmount,
        maxLines: maxLines ?? this.maxLines,
        maxQuantityPerLine: maxQuantityPerLine ?? this.maxQuantityPerLine,
        idleTimeoutSeconds: idleTimeoutSeconds ?? this.idleTimeoutSeconds,
        idleWarningSeconds: idleWarningSeconds ?? this.idleWarningSeconds,
        thanksSeconds: thanksSeconds ?? this.thanksSeconds,
        defaultLanguage: defaultLanguage ?? this.defaultLanguage,
        languages: languages ?? this.languages,
        welcomeText: welcomeText ?? this.welcomeText,
        thanksText: thanksText ?? this.thanksText,
        ticketFooter: ticketFooter ?? this.ticketFooter,
        primaryColor: primaryColor ?? this.primaryColor,
        themeMode: themeMode ?? this.themeMode,
        productCardStyle: productCardStyle ?? this.productCardStyle,
        categoryLayout: categoryLayout ?? this.categoryLayout,
        showDescriptions: showDescriptions ?? this.showDescriptions,
        showPrepTime: showPrepTime ?? this.showPrepTime,
        media: media ?? this.media,
        printCustomerTicket: printCustomerTicket ?? this.printCustomerTicket,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'orderTypes': orderTypes,
        'askCustomerName': askCustomerName,
        'askTableTag': askTableTag,
        'allowLineNotes': allowLineNotes,
        if (maxOrderAmount != null) 'maxOrderAmount': maxOrderAmount,
        'maxLines': maxLines,
        'maxQuantityPerLine': maxQuantityPerLine,
        'idleTimeoutSeconds': idleTimeoutSeconds,
        'idleWarningSeconds': idleWarningSeconds,
        'thanksSeconds': thanksSeconds,
        'defaultLanguage': defaultLanguage,
        'languages': languages,
        'welcomeText': welcomeText,
        'thanksText': thanksText,
        'ticketFooter': ticketFooter,
        'primaryColor': primaryColor,
        'themeMode': themeMode,
        'productCardStyle': productCardStyle,
        'categoryLayout': categoryLayout,
        'showDescriptions': showDescriptions,
        'showPrepTime': showPrepTime,
        'media': [for (final m in media) m.toJson()],
        'printCustomerTicket': printCustomerTicket,
      };

  factory KioskProfile.fromJson(Map<String, dynamic> j) {
    const d = KioskProfile();
    List<String> strings(Object? v, List<String> fallback) =>
        v is List ? v.whereType<String>().toList() : fallback;
    Map<String, String> texts(Object? v) => v is Map
        ? {
            for (final e in v.entries)
              if (e.value is String && (e.value as String).trim().isNotEmpty)
                '${e.key}': e.value as String,
          }
        : const {};
    int integer(Object? v, int fallback) => (v as num?)?.toInt() ?? fallback;

    final types = strings(j['orderTypes'], d.orderTypes)
        .where(allOrderTypes.contains)
        .toList();
    final langs = strings(j['languages'], d.languages)
        .where(allLanguages.contains)
        .toList();
    return KioskProfile(
      enabled: j['enabled'] == true,
      orderTypes: types.isEmpty ? d.orderTypes : types,
      askCustomerName: j['askCustomerName'] == true,
      askTableTag: j['askTableTag'] == true,
      allowLineNotes: j['allowLineNotes'] == true,
      maxOrderAmount: (j['maxOrderAmount'] as num?)?.toDouble(),
      maxLines: integer(j['maxLines'], d.maxLines).clamp(1, 200),
      maxQuantityPerLine:
          integer(j['maxQuantityPerLine'], d.maxQuantityPerLine).clamp(1, 99),
      idleTimeoutSeconds:
          integer(j['idleTimeoutSeconds'], d.idleTimeoutSeconds).clamp(20, 900),
      idleWarningSeconds:
          integer(j['idleWarningSeconds'], d.idleWarningSeconds).clamp(5, 120),
      thanksSeconds: integer(j['thanksSeconds'], d.thanksSeconds).clamp(3, 60),
      defaultLanguage: allLanguages.contains(j['defaultLanguage'])
          ? j['defaultLanguage'] as String
          : d.defaultLanguage,
      languages: langs.isEmpty ? d.languages : langs,
      welcomeText: texts(j['welcomeText']),
      thanksText: texts(j['thanksText']),
      ticketFooter: texts(j['ticketFooter']),
      primaryColor: _isHex(j['primaryColor'])
          ? j['primaryColor'] as String
          : d.primaryColor,
      themeMode: j['themeMode'] == 'dark' ? 'dark' : 'light',
      productCardStyle:
          j['productCardStyle'] == 'compact' ? 'compact' : 'large',
      categoryLayout: j['categoryLayout'] == 'top' ? 'top' : 'side',
      showDescriptions: j['showDescriptions'] != false,
      showPrepTime: j['showPrepTime'] == true,
      media: j['media'] is List
          ? [
              for (final m in (j['media'] as List).whereType<Map>())
                KioskMedia.fromJson(m.cast<String, dynamic>()),
            ].where((m) => m.url.isNotEmpty).toList()
          : const [],
      printCustomerTicket: j['printCustomerTicket'] != false,
    );
  }

  static bool _isHex(Object? v) =>
      v is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(v);
}

/// Business identity and money format, read from what the till already
/// stores, so the kiosk header matches the till's tickets.
class KioskBusiness {
  final String name;
  final String? address;
  final String? phone;
  final bool hasLogo;
  final String currencySymbol;

  const KioskBusiness({
    required this.name,
    this.address,
    this.phone,
    this.hasLogo = false,
    required this.currencySymbol,
  });
}

/// The `GET /kiosk/v1/config` body, its [version] being a hash of the rest:
/// it moves whenever anything a kiosk shows from it moves.
Map<String, dynamic> kioskConfigBody({
  required KioskProfile profile,
  required KioskBusiness business,
  required int kioskId,
  required String kioskName,
}) {
  final body = <String, dynamic>{
    'kiosk': {'id': kioskId, 'name': kioskName},
    'business': {
      'name': business.name,
      if (business.address != null && business.address!.isNotEmpty)
        'address': business.address,
      if (business.phone != null && business.phone!.isNotEmpty)
        'phone': business.phone,
      if (business.hasLogo) 'logoPath': '/kiosk/v1/assets/logo',
    },
    'currency': {
      'symbol': business.currencySymbol,
      'decimals': 2,
      'symbolPosition': 'after',
    },
    'languages': {
      'default': profile.defaultLanguage,
      'available': profile.languages,
    },
    'ordering': {
      'orderTypes': profile.orderTypes,
      'askCustomerName': profile.askCustomerName,
      'askTableTag': profile.askTableTag,
      'allowLineNotes': profile.allowLineNotes,
      if (profile.maxOrderAmount != null)
        'maxOrderAmount': profile.maxOrderAmount,
      'maxLines': profile.maxLines,
      'maxQuantityPerLine': profile.maxQuantityPerLine,
    },
    // v1: the customer pays at the counter. AT_KIOSK arrives with the card
    // terminal (docs/KIOSK_API.md §4.9).
    'payment': {
      'modes': ['AT_COUNTER'],
      'kitchenFireOn': 'PLACED',
    },
    'timing': {
      'idleTimeoutSeconds': profile.idleTimeoutSeconds,
      'idleWarningSeconds': profile.idleWarningSeconds,
      'thanksSeconds': profile.thanksSeconds,
    },
    'texts': {
      'welcome': profile.welcomeText,
      'thanks': profile.thanksText,
      'ticketFooter': profile.ticketFooter,
    },
    'theme': {
      'primaryColor': profile.primaryColor,
      'mode': profile.themeMode,
      'productCardStyle': profile.productCardStyle,
      'categoryLayout': profile.categoryLayout,
      'showDescriptions': profile.showDescriptions,
      'showPrepTime': profile.showPrepTime,
    },
    'media': [for (final m in profile.media) m.toJson()],
    'printing': {'printCustomerTicket': profile.printCustomerTicket},
  };
  return {'version': kioskVersionOf(body), ...body};
}

/// Short content hash used for every kiosk version and ETag.
String kioskVersionOf(Object json) =>
    md5.convert(utf8.encode(jsonEncode(json))).toString().substring(0, 16);

class KioskProfileNotifier extends StateNotifier<KioskProfile> {
  static const prefsKey = 'kiosk_profile_v1';
  final SharedPreferences _prefs;

  KioskProfileNotifier(this._prefs) : super(_read(_prefs));

  static KioskProfile _read(SharedPreferences prefs) {
    final raw = prefs.getString(prefsKey);
    if (raw == null || raw.isEmpty) return const KioskProfile();
    try {
      return KioskProfile.fromJson(
          (jsonDecode(raw) as Map).cast<String, dynamic>());
    } catch (_) {
      return const KioskProfile();
    }
  }

  Future<void> save(KioskProfile profile) async {
    state = profile;
    await _prefs.setString(prefsKey, jsonEncode(profile.toJson()));
  }
}

final kioskProfileProvider =
    StateNotifierProvider<KioskProfileNotifier, KioskProfile>(
        (ref) => KioskProfileNotifier(ref.watch(sharedPreferencesProvider)));
