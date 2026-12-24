import 'dart:convert';

import 'package:crypto/crypto.dart' show md5;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../providers/database_providers.dart' show sharedPreferencesProvider;

/// Where uploaded kiosk media is served (see KioskMediaStore).
const kioskMediaPathPrefix = '/kiosk/v1/assets/media/';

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

/// A starting look for the kiosk. Picking one in the till's dialog sets the
/// mode, colours and corners below; the kiosk carries the same table to fill
/// in whatever the profile leaves unset.
class KioskTemplate {
  final String id;
  final String mode;
  final String primaryColor;
  final String accentColor;
  final String corners;

  const KioskTemplate(this.id, this.mode, this.primaryColor, this.accentColor, this.corners);

  static const essential = KioskTemplate('essential', 'light', '#1F3A5F', '#E0A526', 'soft');
  static const signature = KioskTemplate('signature', 'dark', '#C8A96A', '#C8A96A', 'sharp');
  static const bistro = KioskTemplate('bistro', 'light', '#B5452B', '#2F5D50', 'round');
  static const express = KioskTemplate('express', 'light', '#D62828', '#FFB703', 'soft');

  static const all = [essential, signature, bistro, express];

  static KioskTemplate of(String id) =>
      all.firstWhere((t) => t.id == id, orElse: () => essential);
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

  /// One of [KioskTemplate.all]'s ids.
  final String template;

  /// Optional `#RRGGBB` overrides; null = the template's own.
  final String? accentColor;
  final String? backgroundColor;
  final String? surfaceColor;
  final String? textColor;

  /// `sharp`, `soft` or `round`; null = the template's.
  final String? corners;

  /// Logo on the idle screen: `center`, `top` or `hidden`.
  final String logoIdle;

  /// Logo in the ordering screens' header: `start`, `center` or `hidden`.
  final String logoHeader;

  /// `small`, `medium` or `large`.
  final String logoSize;

  /// The business name next to (or instead of) the logo.
  final bool logoShowName;

  /// Idle screen: `fullscreen` (media edge to edge) or `split` (media above a
  /// brand panel).
  final String idleLayout;
  final bool idleVideoSound;
  final bool idleShowWelcome;

  /// A photo per order type: `{'DINE_IN': '/kiosk/v1/assets/media/…'}`.
  final Map<String, String> orderTypeImages;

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
    this.template = 'essential',
    this.accentColor,
    this.backgroundColor,
    this.surfaceColor,
    this.textColor,
    this.corners,
    this.logoIdle = 'center',
    this.logoHeader = 'start',
    this.logoSize = 'medium',
    this.logoShowName = true,
    this.idleLayout = 'fullscreen',
    this.idleVideoSound = false,
    this.idleShowWelcome = true,
    this.orderTypeImages = const {},
    this.media = const [],
    this.printCustomerTicket = true,
  });

  static const allOrderTypes = ['DINE_IN', 'TAKE_AWAY'];
  static const allLanguages = ['fr', 'ar', 'en'];
  static const allCorners = ['sharp', 'soft', 'round'];
  static const allLogoIdle = ['center', 'top', 'hidden'];
  static const allLogoHeader = ['start', 'center', 'hidden'];
  static const allLogoSizes = ['small', 'medium', 'large'];
  static const allIdleLayouts = ['fullscreen', 'split'];

  /// This profile with [t]'s mode, colours and corners, overrides cleared.
  KioskProfile withTemplate(KioskTemplate t) => copyWith(
        template: t.id,
        themeMode: t.mode,
        primaryColor: t.primaryColor,
        accentColor: () => t.accentColor,
        backgroundColor: () => null,
        surfaceColor: () => null,
        textColor: () => null,
        corners: () => null,
      );

  /// Every uploaded file this profile points at (`<hash>.<ext>`).
  Set<String> get mediaFileNames => {
        for (final url in [...media.map((m) => m.url), ...orderTypeImages.values])
          if (url.startsWith(kioskMediaPathPrefix)) url.substring(kioskMediaPathPrefix.length),
      };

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
    String? template,
    String? Function()? accentColor,
    String? Function()? backgroundColor,
    String? Function()? surfaceColor,
    String? Function()? textColor,
    String? Function()? corners,
    String? logoIdle,
    String? logoHeader,
    String? logoSize,
    bool? logoShowName,
    String? idleLayout,
    bool? idleVideoSound,
    bool? idleShowWelcome,
    Map<String, String>? orderTypeImages,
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
        template: template ?? this.template,
        accentColor: accentColor != null ? accentColor() : this.accentColor,
        backgroundColor:
            backgroundColor != null ? backgroundColor() : this.backgroundColor,
        surfaceColor: surfaceColor != null ? surfaceColor() : this.surfaceColor,
        textColor: textColor != null ? textColor() : this.textColor,
        corners: corners != null ? corners() : this.corners,
        logoIdle: logoIdle ?? this.logoIdle,
        logoHeader: logoHeader ?? this.logoHeader,
        logoSize: logoSize ?? this.logoSize,
        logoShowName: logoShowName ?? this.logoShowName,
        idleLayout: idleLayout ?? this.idleLayout,
        idleVideoSound: idleVideoSound ?? this.idleVideoSound,
        idleShowWelcome: idleShowWelcome ?? this.idleShowWelcome,
        orderTypeImages: orderTypeImages ?? this.orderTypeImages,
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
        'template': template,
        if (accentColor != null) 'accentColor': accentColor,
        if (backgroundColor != null) 'backgroundColor': backgroundColor,
        if (surfaceColor != null) 'surfaceColor': surfaceColor,
        if (textColor != null) 'textColor': textColor,
        if (corners != null) 'corners': corners,
        'logoIdle': logoIdle,
        'logoHeader': logoHeader,
        'logoSize': logoSize,
        'logoShowName': logoShowName,
        'idleLayout': idleLayout,
        'idleVideoSound': idleVideoSound,
        'idleShowWelcome': idleShowWelcome,
        'orderTypeImages': orderTypeImages,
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
    String oneOf(Object? v, List<String> allowed, String fallback) =>
        v is String && allowed.contains(v) ? v : fallback;
    String? hex(Object? v) => _isHex(v) ? v as String : null;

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
      template: oneOf(j['template'],
          [for (final t in KioskTemplate.all) t.id], d.template),
      accentColor: hex(j['accentColor']),
      backgroundColor: hex(j['backgroundColor']),
      surfaceColor: hex(j['surfaceColor']),
      textColor: hex(j['textColor']),
      corners: allCorners.contains(j['corners']) ? j['corners'] as String : null,
      logoIdle: oneOf(j['logoIdle'], allLogoIdle, d.logoIdle),
      logoHeader: oneOf(j['logoHeader'], allLogoHeader, d.logoHeader),
      logoSize: oneOf(j['logoSize'], allLogoSizes, d.logoSize),
      logoShowName: j['logoShowName'] != false,
      idleLayout: oneOf(j['idleLayout'], allIdleLayouts, d.idleLayout),
      idleVideoSound: j['idleVideoSound'] == true,
      idleShowWelcome: j['idleShowWelcome'] != false,
      orderTypeImages: {
        for (final e in texts(j['orderTypeImages']).entries)
          if (allOrderTypes.contains(e.key)) e.key: e.value,
      },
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
      'template': profile.template,
      if (profile.accentColor != null) 'accentColor': profile.accentColor,
      if (profile.backgroundColor != null)
        'backgroundColor': profile.backgroundColor,
      if (profile.surfaceColor != null) 'surfaceColor': profile.surfaceColor,
      if (profile.textColor != null) 'textColor': profile.textColor,
      if (profile.corners != null) 'corners': profile.corners,
      'logo': {
        'idle': profile.logoIdle,
        'header': profile.logoHeader,
        'size': profile.logoSize,
        'showName': profile.logoShowName,
      },
      'idle': {
        'layout': profile.idleLayout,
        'videoSound': profile.idleVideoSound,
        'showWelcome': profile.idleShowWelcome,
      },
      'orderTypes': {
        for (final type in profile.orderTypes)
          if (profile.orderTypeImages[type] != null)
            type: {'imagePath': profile.orderTypeImages[type]},
      },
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
