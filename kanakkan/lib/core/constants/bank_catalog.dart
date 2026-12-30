/// Catalog of major Indian banks with known SMS/email alert metadata and
/// bank-specific setup instructions for reliable transaction capture.
class BankProfile {
  final String id;
  final String shortName;
  final String displayName;
  final List<String> aliases;
  final List<String> smsSenders;
  final List<String> emailDomains;
  final bool supportsInstantSms;
  final bool supportsEmailAlerts;
  final String captureSummary;
  final List<String> smsSetupSteps;
  final List<String> emailSetupSteps;

  const BankProfile({
    required this.id,
    required this.shortName,
    required this.displayName,
    required this.aliases,
    required this.smsSenders,
    required this.emailDomains,
    this.supportsInstantSms = true,
    this.supportsEmailAlerts = true,
    required this.captureSummary,
    required this.smsSetupSteps,
    required this.emailSetupSteps,
  });
}

class BankCatalog {
  BankCatalog._();

  static const BankProfile other = BankProfile(
    id: 'other',
    shortName: '',
    displayName: 'Other Bank',
    aliases: [],
    smsSenders: [],
    emailDomains: [],
    captureSummary:
        'Works with standard Indian bank SMS, UPI app notifications, and bank alert emails.',
    smsSetupSteps: [
      'Ensure SMS transaction alerts are enabled in your bank mobile app or branch.',
      'Grant SMS & Notification Listener permissions in Kanakkan Settings → Auto-Tracking.',
      'Enter the last 4 digits of your account so SMS/email alerts match automatically.',
    ],
    emailSetupSteps: [
      'Open your bank NetBanking or mobile app → Profile / Alert Settings.',
      'Enable instant Email Alerts for debit, credit, and UPI transactions.',
      'Connect the same Gmail account in Kanakkan to capture missed SMS alerts.',
    ],
  );

  static const List<BankProfile> supportedBanks = [
    BankProfile(
      id: 'canara',
      shortName: 'Canara Bank',
      displayName: 'Canara Bank',
      aliases: ['canara', 'cnrb', 'canbnk'],
      smsSenders: ['CANBNK', 'CANARA'],
      emailDomains: ['canarabank.com', 'canarabank.in'],
      captureSummary:
          'Reliable SMS + UPI notification capture. Enable e-Statement / debit email alerts for Gmail backup.',
      smsSetupSteps: [
        'Open Canara ai1 app → More → SMS Alerts (or visit NetBanking → Value Added Services).',
        'Enable instant SMS alerts for all debit & UPI transactions (minimum threshold ₹1).',
        'Add your account last 4 digits here so Kanakkan maps CANBNK messages accurately.',
      ],
      emailSetupSteps: [
        'Log in to Canara NetBanking → Profile / Alert Preferences.',
        'Verify your primary Gmail address and enable Transaction Email Alerts.',
        'Keep promotional emails separate; Kanakkan only parses bank transaction alerts.',
      ],
    ),
    BankProfile(
      id: 'sbi',
      shortName: 'SBI',
      displayName: 'State Bank of India (SBI)',
      aliases: ['sbi', 'state bank', 'sbin'],
      smsSenders: ['SBIINB', 'CBSSBI', 'SBIPSG', 'SBIUPI', 'ATMSBI'],
      emailDomains: ['sbi.co.in', 'onlinesbi.sbi'],
      captureSummary:
          'SBI sends SMS for most debits; small UPI alerts may arrive faster via GPay/PhonePe notifications or Gmail.',
      smsSetupSteps: [
        'Log in to OnlineSBI or YONO SBI → Services → SMS Alerts.',
        'Set debit/credit alert threshold to ₹1 so small UPI spends are not skipped.',
        'Enable Notification Listener in Kanakkan for instant GPay/PhonePe backup.',
      ],
      emailSetupSteps: [
        'Open OnlineSBI → Profile → Update Email ID & Alert Settings.',
        'Enable transaction email alerts for your savings account.',
      ],
    ),
    BankProfile(
      id: 'hdfc',
      shortName: 'HDFC Bank',
      displayName: 'HDFC Bank',
      aliases: ['hdfc', 'hdfcbk'],
      smsSenders: ['HDFCBK', 'HDFCBN'],
      emailDomains: ['hdfcbank.net', 'hdfcbank.com'],
      captureSummary:
          'HDFC InstaAlerts supports both instant SMS and detailed email alerts (including UPI VPA & reference).',
      smsSetupSteps: [
        'Open HDFC MobileBanking or NetBanking → InstaAlerts (top right / Profile).',
        'Enable Debit, Credit, and UPI alerts via SMS with ₹1 minimum amount.',
      ],
      emailSetupSteps: [
        'In HDFC NetBanking → InstaAlerts, tick Email alongside SMS for every alert type.',
        'HDFC sends alerts from alerts@hdfcbank.net with full merchant/UPI details.',
      ],
    ),
    BankProfile(
      id: 'icici',
      shortName: 'ICICI Bank',
      displayName: 'ICICI Bank',
      aliases: ['icici', 'icicib'],
      smsSenders: ['ICICIB', 'ICICBK'],
      emailDomains: ['icicibank.com'],
      captureSummary:
          'ICICI iMobile supports instant SMS and email alerts for UPI, cards, and NetBanking.',
      smsSetupSteps: [
        'Open iMobile Pay → Services → Insta Alerts / Alert Preferences.',
        'Turn ON SMS alerts for Debit, Credit, and UPI transactions above ₹1.',
      ],
      emailSetupSteps: [
        'In iMobile Pay or ICICI NetBanking → Customer Service → Update Email / Alerts.',
        'Enable Email transaction alerts to capture spends even when SMS is delayed.',
      ],
    ),
    BankProfile(
      id: 'axis',
      shortName: 'Axis Bank',
      displayName: 'Axis Bank',
      aliases: ['axis', 'axisbk', 'utib'],
      smsSenders: ['AXISBK', 'AXISBN'],
      emailDomains: ['axisbank.com'],
      captureSummary:
          'Axis sends SMS & email alerts for UPI and card spends; set alert threshold to ₹1.',
      smsSetupSteps: [
        'Open Axis Mobile app → Services → Alerts & Notifications.',
        'Enable SMS alerts for all debit/credit transactions starting from ₹1.',
      ],
      emailSetupSteps: [
        'In Axis NetBanking → Services → Manage Alerts, enable Email alerts.',
        'Ensure your Gmail address is verified for instant transaction alerts.',
      ],
    ),
    BankProfile(
      id: 'kotak',
      shortName: 'Kotak Bank',
      displayName: 'Kotak Mahindra Bank',
      aliases: ['kotak', 'kkbk', 'kotakb'],
      smsSenders: ['KOTAKB', 'KKBK'],
      emailDomains: ['kotak.com'],
      captureSummary:
          'Kotak 811/Mobile app sends instant SMS, push, and email alerts for UPI & debit card spends.',
      smsSetupSteps: [
        'Open Kotak Mobile Banking → Profile / Service Requests → SMS Alerts.',
        'Enable Debit & UPI transaction SMS alerts with ₹1 threshold.',
      ],
      emailSetupSteps: [
        'Enable Email transaction alerts in Kotak NetBanking → Profile → Alert Settings.',
      ],
    ),
    BankProfile(
      id: 'indian_bank',
      shortName: 'Indian Bank',
      displayName: 'Indian Bank',
      aliases: ['indian bank', 'idib', 'indbnk'],
      smsSenders: ['INDBNK', 'IDIB'],
      emailDomains: ['indianbank.co.in', 'indianbank.in'],
      captureSummary:
          'Indian Bank sends SMS alerts for debits; enable UPI app notifications as a fast fallback.',
      smsSetupSteps: [
        'Open IndOASIS app → Value Added Services → SMS Alert Registration.',
        'Verify your mobile number and enable alerts for all debit amounts.',
      ],
      emailSetupSteps: [
        'Register your Gmail in IndOASIS / NetBanking for transaction & e-statement alerts.',
      ],
    ),
    BankProfile(
      id: 'iob',
      shortName: 'IOB',
      displayName: 'Indian Overseas Bank (IOB)',
      aliases: ['iob', 'indian overseas', 'ioba'],
      smsSenders: ['IOBCHN', 'IOBBNK'],
      emailDomains: ['iob.in', 'iobnet.co.in'],
      captureSummary:
          'IOB sends SMS alerts from IOBCHN/IOBBNK; pair with UPI notifications for zero missed spends.',
      smsSetupSteps: [
        'Log in to IOB NetBanking or IOB Mobile → Preferences → SMS Alerts.',
        'Enable instant alerts for all debit and UPI transactions.',
      ],
      emailSetupSteps: [
        'Enable Email alerts in IOB NetBanking → Profile / Alert Preferences.',
      ],
    ),
    BankProfile(
      id: 'bob',
      shortName: 'Bank of Baroda',
      displayName: 'Bank of Baroda (BOB)',
      aliases: ['bob', 'baroda', 'barb', 'bobtxns'],
      smsSenders: ['BOBTXN', 'BOBSMS'],
      emailDomains: ['bankofbaroda.co.in', 'bankofbaroda.com'],
      captureSummary:
          'BOB World supports SMS & email alerts for UPI, IMPS, and debit card spends.',
      smsSetupSteps: [
        'Open bob World app → More → Alerts / SMS Banking.',
        'Activate SMS alerts for debit transactions starting at ₹1.',
      ],
      emailSetupSteps: [
        'In bob World or Baroda Connect → Profile, enable transaction Email alerts.',
      ],
    ),
    BankProfile(
      id: 'pnb',
      shortName: 'PNB',
      displayName: 'Punjab National Bank (PNB)',
      aliases: ['pnb', 'punjab national', 'punb'],
      smsSenders: ['PNBSMS', 'PUNBNK'],
      emailDomains: ['pnb.co.in', 'pnbindia.in'],
      captureSummary:
          'PNB One supports SMS alerts; pair with UPI notification capture for instant tracking.',
      smsSetupSteps: [
        'Open PNB One → Services → SMS Alert Settings.',
        'Enable alerts for all debit/credit transactions with ₹1 minimum.',
      ],
      emailSetupSteps: [
        'Update & verify Gmail in PNB Internet Banking → Personal Settings → Email Alerts.',
      ],
    ),
    BankProfile(
      id: 'federal',
      shortName: 'Federal Bank',
      displayName: 'Federal Bank / Fi / Jupiter',
      aliases: ['federal', 'fdrl', 'fedbnk', 'jupiter', 'fi'],
      smsSenders: ['FEDBNK', 'FDRL'],
      emailDomains: ['federalbank.co.in'],
      captureSummary:
          'Federal Bank (and Fi/Jupiter accounts) send clean SMS and email alerts with UPI details.',
      smsSetupSteps: [
        'Open FedMobile → Settings → Alerts & Notifications.',
        'Ensure SMS alerts are active for all UPI and card debits.',
      ],
      emailSetupSteps: [
        'Enable Email transaction alerts in FedNet / FedMobile profile settings.',
      ],
    ),
    BankProfile(
      id: 'idfc',
      shortName: 'IDFC FIRST',
      displayName: 'IDFC FIRST Bank',
      aliases: ['idfc', 'idfb'],
      smsSenders: ['IDFCFB', 'IDFCBK'],
      emailDomains: ['idfcfirstbank.com'],
      captureSummary:
          'IDFC FIRST sends detailed instant SMS and email alerts for every UPI and card spend.',
      smsSetupSteps: [
        'Open IDFC FIRST Bank app → Profile → Notifications & Alerts.',
        'Keep SMS alerts enabled for all debits and credits.',
      ],
      emailSetupSteps: [
        'In IDFC FIRST app → Profile → Alert Preferences, verify Email alerts are ON.',
      ],
    ),
  ];

  static BankProfile? findByName(String rawName) {
    final normalized = rawName.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    for (final bank in supportedBanks) {
      if (bank.shortName.toLowerCase() == normalized ||
          bank.displayName.toLowerCase() == normalized) {
        return bank;
      }
    }
    for (final bank in supportedBanks) {
      for (final alias in bank.aliases) {
        final pattern = RegExp('\\b${RegExp.escape(alias.toLowerCase())}\\b');
        if (pattern.hasMatch(normalized)) {
          return bank;
        }
      }
    }
    return null;
  }
}
