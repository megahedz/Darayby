import 'package:flutter/widgets.dart';
import 'phosphor_glyphs.dart';

import 'theme.dart';

/// الأحجام الثابتة للأيقونات في كل التطبيق:
///  * [nav] 20 — القوائم وصفوف التنقل.
///  * [action] 24 — الأزرار والكروت.
///  * [empty] 32 — الحالات الفاضية والرسائل الكبيرة.
class AppIconSize {
  AppIconSize._();
  static const double nav = 20;
  static const double action = 24;
  static const double empty = 32;
}

/// الأيقونات الدلالية الوحيدة في التطبيق.
///
/// كل شاشة تستخدم اسم المعنى (`AppIcons.sales`) مش اسم الشكل — لو الطقم
/// اتغير تاني، التغيير بيحصل هنا بس. النمط:
///  * regular: الاستخدام العادي.
///  * duotone: الأيقونة النشطة والمميزة (القائمة، الكروت، الحالات الفاضية).
///  * fill: حالة «محدد» في الشريط السفلي والقائمة الجانبية.
class AppIcons {
  AppIcons._();

  // ---- تنقل رئيسي
  static const IconData dashboard = PhReg.squaresFour;
  static const IconData home = PhReg.house;
  static const IconData sales = PhReg.receipt;
  static const IconData purchases = PhReg.shoppingCart;
  static const IconData expenses = PhReg.receiptX;
  static const IconData inventory = PhReg.package;
  static const IconData customers = PhReg.users;
  static const IconData suppliers = PhReg.truck;
  static const IconData banks = PhReg.bank;
  static const IconData bank = banks;
  static const IconData cashBank = PhReg.wallet;
  static const IconData assets = PhReg.factory;
  static const IconData capital = PhReg.piggyBank;
  static const IconData accounts = PhReg.treeStructure;
  static const IconData taxReturns = PhReg.percent;
  static const IconData payroll = PhReg.identificationCard;
  static const IconData reports = PhReg.chartBar;
  static const IconData reportsLine = PhReg.chartLine;
  static const IconData reportsPie = PhReg.chartPie;
  static const IconData settings = PhReg.gear;
  static const IconData settingsTune = PhReg.slidersHorizontal;
  static const IconData contactUs = PhReg.lifebuoy;
  static const IconData notifications = PhReg.bell;
  static const IconData install = PhReg.downloadSimple;
  static const IconData more = PhReg.dotsThree;
  static const IconData admin = PhReg.shieldCheck;
  static const IconData team = PhReg.usersThree;
  static const IconData account = PhReg.userCircle;
  static const IconData security = PhReg.lockKey;

  // ---- أشخاص وأطراف
  static const IconData user = PhReg.user;
  static const IconData userAdd = PhReg.userPlus;
  static const IconData userRemove = PhReg.userMinus;
  static const IconData userPin = PhReg.userFocus;
  static const IconData userSettings = PhReg.userGear;
  static const IconData idCard = PhReg.identificationBadge;

  // ---- مستندات ومال
  static const IconData invoice = PhReg.invoice;
  static const IconData receipt = PhReg.clipboardText;
  static const IconData ticket = PhReg.ticket;
  static const IconData document = PhReg.fileText;
  static const IconData formula = PhReg.calculator;
  static const IconData money = PhReg.money;
  static const IconData coins = PhReg.coins;
  static const IconData card = PhReg.creditCard;
  static const IconData payments = PhReg.currencyCircleDollar;
  static const IconData bankAccount = PhReg.buildingOffice;
  static const IconData tag = PhReg.tag;
  static const IconData cart = PhReg.basket;
  static const IconData bag = PhReg.shoppingBag;
  static const IconData store = PhReg.storefront;
  static const IconData company = PhReg.buildings;
  static const IconData barcode = PhReg.barcode;
  static const IconData scan = PhReg.scan;
  static const IconData category = PhReg.tagChevron;

  // ---- حركة وأسهم
  static const IconData add = PhReg.plus;
  static const IconData addCircle = PhReg.plusCircle;
  static const IconData addSquare = PhReg.plusSquare;
  static const IconData close = PhReg.x;
  static const IconData cancel = PhReg.xCircle;
  static const IconData check = PhReg.check;
  static const IconData checkCircle = PhReg.checkCircle;
  static const IconData checkCircleOutline = PhReg.checkCircle;
  static const IconData chevronDown = PhReg.caretDown;
  static const IconData chevronUp = PhReg.caretUp;
  static const IconData chevronLeft = PhReg.caretLeft;
  static const IconData chevronRight = PhReg.caretRight;
  static const IconData arrowForward = PhReg.arrowRight;
  static const IconData arrowUpRight = PhReg.arrowUpRight;
  static const IconData arrowDownLeft = PhReg.arrowDownLeft;
  static const IconData subdirectory = PhReg.arrowElbowDownRight;
  static const IconData swap = PhReg.arrowsLeftRight;
  static const IconData trendingUp = PhReg.trendUp;
  static const IconData logout = PhReg.signOut;
  static const IconData menu = PhReg.list;
  static const IconData dot = PhReg.circle;
  static const IconData reply = PhReg.arrowBendUpLeft;

  // ---- إجراءات
  static const IconData edit = PhReg.pencilSimple;
  static const IconData delete = PhReg.trash;
  static const IconData deleteForever = PhReg.trash;
  static const IconData save = PhReg.floppyDisk;
  static const IconData search = PhReg.magnifyingGlass;
  static const IconData refresh = PhReg.arrowsClockwise;
  static const IconData print = PhReg.printer;
  static const IconData share = PhReg.shareNetwork;
  static const IconData download = PhReg.downloadSimple;
  static const IconData attach = PhReg.paperclip;
  static const IconData copy = PhReg.copy;
  static const IconData restore = PhReg.arrowCounterClockwise;
  static const IconData backup = PhReg.cloudArrowUp;
  static const IconData cloudSync = PhReg.cloudArrowDown;
  static const IconData cloudOff = PhReg.cloudSlash;
  static const IconData openInNew = PhReg.arrowSquareOut;
  static const IconData visibility = PhReg.eye;
  static const IconData visibilityOff = PhReg.eyeSlash;
  static const IconData block = PhReg.prohibit;
  static const IconData pause = PhReg.pauseCircle;

  // ---- تواصل وفئات
  static const IconData calendar = PhReg.calendarBlank;
  static const IconData calendarNote = PhReg.calendarDots;
  static const IconData phone = PhReg.phone;
  static const IconData email = PhReg.envelope;
  static const IconData emailAlt = PhReg.at;
  static const IconData emailRead = PhReg.envelopeOpen;
  static const IconData emailUnread = PhReg.envelopeSimple;
  static const IconData chat = PhReg.chatCircle;
  static const IconData location = PhReg.mapPin;
  static const IconData globe = PhReg.globe;
  static const IconData image = PhReg.image;
  static const IconData pdf = PhReg.filePdf;
  static const IconData folderShared = PhReg.folderSimpleStar;
  static const IconData book = PhReg.bookOpen;
  static const IconData grid = PhReg.squaresFour;
  static const IconData device = PhReg.deviceMobile;
  static const IconData brightness = PhReg.sun;
  static const IconData sun = PhReg.sun;
  static const IconData moon = PhReg.moon;
  static const IconData bolt = PhReg.lightning;
  static const IconData wrench = PhReg.wrench;
  static const IconData campaign = PhReg.megaphone;
  static const IconData help = PhReg.question;
  static const IconData numbers = PhReg.hash;

  // ---- حالة وتنبيه
  static const IconData alert = PhReg.warning;
  static const IconData error = PhReg.warningOctagon;
  static const IconData info = PhReg.info;
  static const IconData verified = PhReg.sealCheck;
  static const IconData verifiedUser = PhReg.sealCheck;
  static const IconData lock = PhReg.lock;
  static const IconData lockOpen = PhReg.lockOpen;
  static const IconData key = PhReg.key;
  static const IconData passwordReset = PhReg.lockKeyOpen;
  static const IconData shield = PhReg.shieldStar;


  static final Map<IconData, IconData> _fill = {
    home: PhFill.house,
    dashboard: PhFill.squaresFour,
    sales: PhFill.receipt,
    purchases: PhFill.shoppingCart,
    expenses: PhFill.receiptX,
    inventory: PhFill.package,
    customers: PhFill.users,
    suppliers: PhFill.truck,
    banks: PhFill.bank,
    cashBank: PhFill.wallet,
    assets: PhFill.factory,
    capital: PhFill.piggyBank,
    accounts: PhFill.treeStructure,
    taxReturns: PhFill.percent,
    payroll: PhFill.identificationCard,
    reports: PhFill.chartBar,
    settings: PhFill.gear,
    contactUs: PhFill.lifebuoy,
    notifications: PhFill.bell,
    install: PhFill.downloadSimple,
    more: PhFill.dotsThree,
    admin: PhFill.shieldCheck,
    team: PhFill.usersThree,
    account: PhFill.userCircle,
    user: PhFill.user,
    userAdd: PhFill.userPlus,
    invoice: PhFill.invoice,
    receipt: PhFill.clipboardText,
    document: PhFill.fileText,
    money: PhFill.money,
    card: PhFill.creditCard,
    bankAccount: PhFill.buildingOffice,
    tag: PhFill.tag,
    store: PhFill.storefront,
    company: PhFill.buildings,
    barcode: PhFill.barcode,
    scan: PhFill.scan,
    checkCircle: PhFill.checkCircle,
    alert: PhFill.warning,
    error: PhFill.warningOctagon,
    info: PhFill.info,
    calendar: PhFill.calendarBlank,
    lock: PhFill.lock,
  };


  /// نفس الأيقونة ممتلئة — لحالة «محدد» في القوائم.
  static IconData fill(IconData icon) => _fill[icon] ?? icon;

  /// أيقونة التنقل: ممتلئة لما تكون الصفحة الحالية، عادية لو مش نشطة.
  static IconData nav(IconData icon, {required bool selected}) =>
      selected ? fill(icon) : icon;
}

/// ألوان الدلالة للأيقونات — لون واحد لكل معنى، من الثيم، فتشتغل فاتح
/// وداكن. الخلفية تُشتق منه بشفافية خفيفة داخل `AppIconBadge`.
///
/// القواعد الثابتة: مبيعات/قبض أخضر، مشتريات/صرف كحلي، مصروفات ذهبي،
/// تحذير/سند صرف أحمر، ضرائب بنفسجي، تحويل أزرق.
class AppIconTone {
  AppIconTone._();

  static Color get sales => AppColors.green;
  static Color get purchases => AppColors.navy;
  static Color get expenses => AppColors.amber;
  static Color get warning => AppColors.red;
  static Color get taxes => AppColors.purple;
  static Color get transfer => AppColors.blue;

  static Color get success => AppColors.green;
  static Color get info => AppColors.blue;
  static Color get stock => AppColors.teal;
  static Color get neutral => AppColors.neutralFg;
  static Color get accent => AppColors.accent;
}
