import 'dart:convert';

enum QrFieldKind {
  code,
  category,
  bank,
  account,
  money,
  note,
  person,
  phone,
  email,
  organization,
  address,
  link,
  domain,
  wifi,
  password,
  security,
  date,
  location,
  info,
}

class QrDetailField {
  const QrDetailField({
    required this.label,
    required this.value,
    this.kind = QrFieldKind.info,
    this.bold = false,
  });

  final String label;
  final String value;
  final QrFieldKind kind;
  final bool bold;
}

class QrParsedDetail {
  const QrParsedDetail({
    required this.categoryLabel,
    required this.fields,
    required this.isStructured,
  });

  final String categoryLabel;
  final List<QrDetailField> fields;
  final bool isStructured;
}

/// Parses generic QR / barcode payloads into structured, human-readable fields
/// so detail screens display each piece of information on its own row instead
/// of dumping the entire payload into a single block.
class QrDetailParser {
  static const Map<String, String> _vnBankBins = {
    '970436': 'Vietcombank',
    '970415': 'VietinBank',
    '970418': 'BIDV',
    '970405': 'Agribank',
    '970407': 'Techcombank',
    '970422': 'MB Bank',
    '970416': 'ACB',
    '970432': 'VPBank',
    '970423': 'TPBank',
    '970403': 'Sacombank',
    '970441': 'VIB',
    '970437': 'HDBank',
    '970448': 'OCB',
    '970426': 'MSB',
    '970443': 'SHB',
    '970431': 'Eximbank',
    '970428': 'Nam A Bank',
    '970449': 'LPBank',
    '970440': 'SeABank',
    '970412': 'PVcomBank',
    '970429': 'SCB',
    '970425': 'ABBank',
    '970409': 'Bac A Bank',
    '970427': 'VietABank',
    '970433': 'VietBank',
    '970454': 'BVBank / Timo',
    '970452': 'KienlongBank',
    '970430': 'PGBank',
    '970419': 'NCB',
    '970414': 'OceanBank',
    '970438': 'BaoViet Bank',
    '970406': 'DongA Bank',
    '970424': 'Shinhan Bank',
    '970457': 'Woori Bank',
    '970458': 'UOB',
    '970410': 'Standard Chartered',
    '422589': 'CIMB',
    '970439': 'Public Bank',
    '970442': 'Hong Leong Bank',
    '970400': 'SaigonBank',
    '970446': 'Co-opBank',
    '963388': 'Timo',
    '971005': 'Viettel Money',
    '971011': 'VNPT Money',
    '546034': 'CAKE by VPBank',
    '546035': 'Ubank by VPBank',
  };

  static QrParsedDetail parse(
    String rawValue, {
    String formatLabel = '',
  }) {
    final cleaned = rawValue
        .replaceAll(RegExp(r'[\uFEFF\u200B-\u200D\x00]'), '')
        .trim();
    final trimmedFormat = formatLabel.trim();

    if (cleaned.isEmpty) {
      return QrParsedDetail(
        categoryLabel:
            trimmedFormat.isNotEmpty ? trimmedFormat : 'Mã vạch / QR',
        fields: [
          if (trimmedFormat.isNotEmpty)
            QrDetailField(
              label: 'Loại / Định dạng mã',
              value: trimmedFormat,
              kind: QrFieldKind.category,
            ),
        ],
        isStructured: false,
      );
    }

    // 1. VietQR / EMVCo banking QR
    final vietQr = _tryParseEmvQr(cleaned, trimmedFormat);
    if (vietQr != null) return vietQr;

    // 2. Wi-Fi QR
    final wifi = _tryParseWifi(cleaned, trimmedFormat);
    if (wifi != null) return wifi;

    // 3. vCard / MECARD contact QR
    final vcard = _tryParseVCard(cleaned, trimmedFormat);
    if (vcard != null) return vcard;
    final mecard = _tryParseMeCard(cleaned, trimmedFormat);
    if (mecard != null) return mecard;

    // 4. JSON object QR
    final jsonResult = _tryParseJson(cleaned, trimmedFormat);
    if (jsonResult != null) return jsonResult;

    // 5. URL (http / https)
    final urlResult = _tryParseUrl(cleaned, trimmedFormat);
    if (urlResult != null) return urlResult;

    // 6. mailto / tel / sms / geo URI
    final schemeResult = _tryParseSpecialUri(cleaned, trimmedFormat);
    if (schemeResult != null) return schemeResult;

    // 7. Multiline text / Key-Value lines
    final multilineResult = _tryParseMultiline(cleaned, trimmedFormat);
    if (multilineResult != null) return multilineResult;

    // 8. Pipe-delimited multi-field QR (`a|b|c`)
    final pipeResult = _tryParsePipeDelimited(cleaned, trimmedFormat);
    if (pipeResult != null) return pipeResult;

    // 9. Semicolon-delimited key-value QR (`k1:v1;k2:v2`)
    final semiResult = _tryParseSemicolonKeyValue(cleaned, trimmedFormat);
    if (semiResult != null) return semiResult;

    // 10. Plain single-value barcode / QR
    return QrParsedDetail(
      categoryLabel: trimmedFormat.isNotEmpty ? trimmedFormat : 'Mã vạch / QR',
      fields: [
        QrDetailField(
          label: 'Giá trị mã vạch / QR',
          value: cleaned,
          kind: QrFieldKind.code,
          bold: true,
        ),
        if (trimmedFormat.isNotEmpty)
          QrDetailField(
            label: 'Loại / Định dạng mã',
            value: trimmedFormat,
            kind: QrFieldKind.category,
          ),
      ],
      isStructured: false,
    );
  }

  static QrParsedDetail? _tryParseEmvQr(String raw, String formatLabel) {
    if (!raw.startsWith('000201') || raw.length < 24) return null;
    final top = _parseTlv(raw);
    if (top == null || top['00'] != '01') return null;

    String? bankBin;
    String? accountNo;
    String? serviceCode;

    final tag38 = top['38'];
    if (tag38 != null) {
      final sub38 = _parseTlv(tag38);
      if (sub38 != null) {
        serviceCode = sub38['02'];
        final beneficiary = sub38['01'];
        if (beneficiary != null) {
          final benTlv = _parseTlv(beneficiary);
          if (benTlv != null) {
            bankBin = benTlv['00'];
            accountNo = benTlv['01'];
          } else {
            accountNo = beneficiary;
          }
        }
      }
    }

    // Fallback: inspect other merchant account tags 26..51
    if (accountNo == null) {
      for (int tag = 26; tag <= 51; tag++) {
        final key = tag.toString().padLeft(2, '0');
        final val = top[key];
        if (val == null) continue;
        final sub = _parseTlv(val);
        if (sub != null && sub['01'] != null && sub['01']!.isNotEmpty) {
          final nested = _parseTlv(sub['01']!);
          if (nested != null) {
            bankBin ??= nested['00'];
            accountNo ??= nested['01'];
          } else {
            accountNo ??= sub['01'];
          }
          break;
        }
      }
    }

    final amountRaw = top['54']?.trim() ?? '';
    final currencyCode = top['53']?.trim() ?? '';
    final merchantName = top['59']?.trim() ?? '';
    final merchantCity = top['60']?.trim() ?? '';

    String transferNote = '';
    String billNumber = '';
    String referenceLabel = '';
    final tag62 = top['62'];
    if (tag62 != null) {
      final sub62 = _parseTlv(tag62);
      if (sub62 != null) {
        transferNote = sub62['08']?.trim() ?? '';
        billNumber = sub62['01']?.trim() ?? '';
        referenceLabel = sub62['05']?.trim() ?? '';
      }
    }

    final fields = <QrDetailField>[];
    if (bankBin != null && bankBin.isNotEmpty) {
      final bankName = _vnBankBins[bankBin];
      fields.add(
        QrDetailField(
          label: 'Ngân hàng',
          value: bankName != null ? '$bankName (BIN $bankBin)' : 'BIN $bankBin',
          kind: QrFieldKind.bank,
          bold: true,
        ),
      );
    }
    if (accountNo != null && accountNo.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: serviceCode == 'QRIBFTTC' ? 'Số thẻ' : 'Số tài khoản',
          value: accountNo,
          kind: QrFieldKind.account,
          bold: true,
        ),
      );
    }
    if (merchantName.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Đơn vị thụ hưởng',
          value: merchantName,
          kind: QrFieldKind.person,
          bold: fields.isEmpty,
        ),
      );
    }
    if (amountRaw.isNotEmpty) {
      final formattedAmount = _formatCurrencyAmount(amountRaw, currencyCode);
      fields.add(
        QrDetailField(
          label: 'Số tiền',
          value: formattedAmount,
          kind: QrFieldKind.money,
          bold: true,
        ),
      );
    }
    if (transferNote.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Nội dung chuyển khoản',
          value: transferNote,
          kind: QrFieldKind.note,
        ),
      );
    }
    if (billNumber.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Số hóa đơn',
          value: billNumber,
          kind: QrFieldKind.code,
        ),
      );
    }
    if (referenceLabel.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Mã tham chiếu',
          value: referenceLabel,
          kind: QrFieldKind.code,
        ),
      );
    }
    if (merchantCity.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Thành phố',
          value: merchantCity,
          kind: QrFieldKind.address,
        ),
      );
    }

    if (fields.isEmpty) return null;

    if (formatLabel.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Loại / Định dạng mã',
          value: tag38 != null ? 'VietQR ($formatLabel)' : formatLabel,
          kind: QrFieldKind.category,
        ),
      );
    }

    return QrParsedDetail(
      categoryLabel: tag38 != null ? 'VietQR • Chuyển khoản' : 'QR Thanh toán',
      fields: fields,
      isStructured: true,
    );
  }

  static Map<String, String>? _parseTlv(String data) {
    final result = <String, String>{};
    int idx = 0;
    while (idx + 4 <= data.length) {
      final tag = data.substring(idx, idx + 2);
      final lenStr = data.substring(idx + 2, idx + 4);
      if (!RegExp(r'^\d{2}$').hasMatch(tag) ||
          !RegExp(r'^\d{2}$').hasMatch(lenStr)) {
        return null;
      }
      final len = int.parse(lenStr);
      final valueStart = idx + 4;
      final valueEnd = valueStart + len;
      if (valueEnd > data.length) return null;
      result[tag] = data.substring(valueStart, valueEnd);
      idx = valueEnd;
    }
    if (idx != data.length || result.isEmpty) return null;
    return result;
  }

  static String _formatCurrencyAmount(String raw, String currencyCode) {
    final parts = raw.split('.');
    final intPart = parts[0].replaceAll(RegExp(r'\D'), '');
    if (intPart.isEmpty) return raw;

    final buf = StringBuffer();
    for (int i = 0; i < intPart.length; i++) {
      final fromRight = intPart.length - i;
      if (i > 0 && fromRight % 3 == 0) buf.write('.');
      buf.write(intPart[i]);
    }
    final formatted = parts.length > 1 && parts[1].isNotEmpty
        ? '$buf,${parts[1]}'
        : buf.toString();
    if (currencyCode == '704') return '$formatted VND';
    if (currencyCode == '840') return '$formatted USD';
    return formatted;
  }

  static QrParsedDetail? _tryParseWifi(String raw, String formatLabel) {
    if (!raw.toUpperCase().startsWith('WIFI:')) return null;
    final body = raw.substring(5);
    final segments = _splitEscaped(body, ';');

    String ssid = '';
    String password = '';
    String security = '';
    String hidden = '';

    for (final seg in segments) {
      final colonIdx = seg.indexOf(':');
      if (colonIdx <= 0) continue;
      final key = seg.substring(0, colonIdx).trim().toUpperCase();
      final val = _unescapeQrValue(seg.substring(colonIdx + 1));
      switch (key) {
        case 'S':
          ssid = val;
          break;
        case 'P':
          password = val;
          break;
        case 'T':
          security = val;
          break;
        case 'H':
          hidden = val;
          break;
      }
    }

    if (ssid.isEmpty && password.isEmpty) return null;

    final fields = <QrDetailField>[
      if (ssid.isNotEmpty)
        QrDetailField(
          label: 'Tên mạng (SSID)',
          value: ssid,
          kind: QrFieldKind.wifi,
          bold: true,
        ),
      if (password.isNotEmpty)
        QrDetailField(
          label: 'Mật khẩu',
          value: password,
          kind: QrFieldKind.password,
          bold: true,
        ),
      if (security.isNotEmpty)
        QrDetailField(
          label: 'Bảo mật',
          value: security == 'nopass' ? 'Không mật khẩu' : security,
          kind: QrFieldKind.security,
        ),
      if (hidden.toLowerCase() == 'true')
        const QrDetailField(
          label: 'Mạng ẩn',
          value: 'Có',
          kind: QrFieldKind.info,
        ),
      if (formatLabel.isNotEmpty)
        QrDetailField(
          label: 'Loại / Định dạng mã',
          value: formatLabel,
          kind: QrFieldKind.category,
        ),
    ];

    return QrParsedDetail(
      categoryLabel: 'QR Wi-Fi',
      fields: fields,
      isStructured: true,
    );
  }

  static QrParsedDetail? _tryParseVCard(String raw, String formatLabel) {
    if (!raw.toUpperCase().contains('BEGIN:VCARD')) return null;
    final lines = raw.split(RegExp(r'\r?\n'));
    final fields = <QrDetailField>[];
    String fallbackName = '';

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final upper = trimmed.toUpperCase();
      if (upper == 'BEGIN:VCARD' ||
          upper == 'END:VCARD' ||
          upper.startsWith('VERSION:')) {
        continue;
      }
      final colonIdx = trimmed.indexOf(':');
      if (colonIdx <= 0) continue;
      final keyPart = trimmed.substring(0, colonIdx).toUpperCase();
      final baseKey = keyPart.split(';').first.trim();
      final val = trimmed.substring(colonIdx + 1).trim();
      if (val.isEmpty) continue;

      switch (baseKey) {
        case 'FN':
          fields.add(
            QrDetailField(
              label: 'Họ và tên',
              value: val,
              kind: QrFieldKind.person,
              bold: true,
            ),
          );
          break;
        case 'N':
          final parts =
              val.split(';').map((e) => e.trim()).where((e) => e.isNotEmpty);
          fallbackName = parts.join(' ');
          break;
        case 'TEL':
          fields.add(
            QrDetailField(
              label: 'Số điện thoại',
              value: val,
              kind: QrFieldKind.phone,
              bold: true,
            ),
          );
          break;
        case 'EMAIL':
          fields.add(
            QrDetailField(
              label: 'Email',
              value: val,
              kind: QrFieldKind.email,
            ),
          );
          break;
        case 'ORG':
          fields.add(
            QrDetailField(
              label: 'Tổ chức / Công ty',
              value: val.replaceAll(';', ' • '),
              kind: QrFieldKind.organization,
            ),
          );
          break;
        case 'TITLE':
          fields.add(
            QrDetailField(
              label: 'Chức vụ',
              value: val,
              kind: QrFieldKind.info,
            ),
          );
          break;
        case 'ADR':
          final addr = val
              .split(';')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .join(', ');
          if (addr.isNotEmpty) {
            fields.add(
              QrDetailField(
                label: 'Địa chỉ',
                value: addr,
                kind: QrFieldKind.address,
              ),
            );
          }
          break;
        case 'URL':
          fields.add(
            QrDetailField(
              label: 'Website',
              value: val,
              kind: QrFieldKind.link,
            ),
          );
          break;
        case 'NOTE':
          fields.add(
            QrDetailField(
              label: 'Ghi chú',
              value: val,
              kind: QrFieldKind.note,
            ),
          );
          break;
      }
    }

    if (fallbackName.isNotEmpty &&
        !fields.any((f) => f.label == 'Họ và tên')) {
      fields.insert(
        0,
        QrDetailField(
          label: 'Họ và tên',
          value: fallbackName,
          kind: QrFieldKind.person,
          bold: true,
        ),
      );
    }

    if (fields.isEmpty) return null;

    if (formatLabel.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Loại / Định dạng mã',
          value: formatLabel,
          kind: QrFieldKind.category,
        ),
      );
    }

    return QrParsedDetail(
      categoryLabel: 'QR Danh bạ (vCard)',
      fields: fields,
      isStructured: true,
    );
  }

  static QrParsedDetail? _tryParseMeCard(String raw, String formatLabel) {
    if (!raw.toUpperCase().startsWith('MECARD:')) return null;
    final body = raw.substring(7);
    final segments = _splitEscaped(body, ';');
    final fields = <QrDetailField>[];

    for (final seg in segments) {
      final colonIdx = seg.indexOf(':');
      if (colonIdx <= 0) continue;
      final key = seg.substring(0, colonIdx).trim().toUpperCase();
      final val = _unescapeQrValue(seg.substring(colonIdx + 1)).trim();
      if (val.isEmpty) continue;
      switch (key) {
        case 'N':
          fields.add(
            QrDetailField(
              label: 'Họ và tên',
              value: val.replaceAll(',', ' ').replaceAll(RegExp(r'\s+'), ' '),
              kind: QrFieldKind.person,
              bold: true,
            ),
          );
          break;
        case 'TEL':
          fields.add(
            QrDetailField(
              label: 'Số điện thoại',
              value: val,
              kind: QrFieldKind.phone,
              bold: true,
            ),
          );
          break;
        case 'EMAIL':
          fields.add(
            QrDetailField(
              label: 'Email',
              value: val,
              kind: QrFieldKind.email,
            ),
          );
          break;
        case 'ADR':
          fields.add(
            QrDetailField(
              label: 'Địa chỉ',
              value: val,
              kind: QrFieldKind.address,
            ),
          );
          break;
        case 'URL':
          fields.add(
            QrDetailField(
              label: 'Website',
              value: val,
              kind: QrFieldKind.link,
            ),
          );
          break;
        case 'ORG':
          fields.add(
            QrDetailField(
              label: 'Tổ chức',
              value: val,
              kind: QrFieldKind.organization,
            ),
          );
          break;
        case 'NOTE':
          fields.add(
            QrDetailField(
              label: 'Ghi chú',
              value: val,
              kind: QrFieldKind.note,
            ),
          );
          break;
      }
    }

    if (fields.isEmpty) return null;
    if (formatLabel.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Loại / Định dạng mã',
          value: formatLabel,
          kind: QrFieldKind.category,
        ),
      );
    }

    return QrParsedDetail(
      categoryLabel: 'QR Danh bạ (MECARD)',
      fields: fields,
      isStructured: true,
    );
  }

  static QrParsedDetail? _tryParseJson(String raw, String formatLabel) {
    if (!raw.startsWith('{') || !raw.endsWith('}')) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final fields = <QrDetailField>[];

      void visit(Map<dynamic, dynamic> map, {String prefix = ''}) {
        for (final entry in map.entries) {
          final key = entry.key.toString().trim();
          final val = entry.value;
          if (key.isEmpty || val == null) continue;
          if (val is Map) {
            visit(val, prefix: prefix.isEmpty ? key : '$prefix.$key');
          } else if (val is List) {
            final joined = val
                .map((e) => e?.toString().trim() ?? '')
                .where((s) => s.isNotEmpty)
                .join(', ');
            if (joined.isNotEmpty) {
              final label = _humanizeKey(prefix.isEmpty ? key : '$prefix.$key');
              fields.add(
                QrDetailField(
                  label: label,
                  value: joined,
                  kind: _inferKind(key, joined),
                  bold: fields.isEmpty,
                ),
              );
            }
          } else {
            final str = val.toString().trim();
            if (str.isEmpty) continue;
            final label = _humanizeKey(prefix.isEmpty ? key : '$prefix.$key');
            fields.add(
              QrDetailField(
                label: label,
                value: str,
                kind: _inferKind(key, str),
                bold: fields.isEmpty,
              ),
            );
          }
        }
      }

      visit(decoded);
      if (fields.isEmpty) return null;
      if (formatLabel.isNotEmpty) {
        fields.add(
          QrDetailField(
            label: 'Loại / Định dạng mã',
            value: formatLabel,
            kind: QrFieldKind.category,
          ),
        );
      }

      return QrParsedDetail(
        categoryLabel: 'QR Dữ liệu JSON',
        fields: fields,
        isStructured: true,
      );
    } catch (_) {
      return null;
    }
  }

  static QrParsedDetail? _tryParseUrl(String raw, String formatLabel) {
    final lower = raw.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return null;
    }
    if (raw.contains('\n') || raw.contains(' ')) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) return null;

    final fields = <QrDetailField>[
      QrDetailField(
        label: 'Liên kết (URL)',
        value: raw,
        kind: QrFieldKind.link,
        bold: true,
      ),
      QrDetailField(
        label: 'Tên miền',
        value: uri.host,
        kind: QrFieldKind.domain,
      ),
      if (uri.path.isNotEmpty && uri.path != '/')
        QrDetailField(
          label: 'Đường dẫn',
          value: uri.path,
          kind: QrFieldKind.info,
        ),
    ];

    for (final entry in uri.queryParameters.entries) {
      final k = entry.key.trim();
      final v = entry.value.trim();
      if (k.isEmpty || v.isEmpty) continue;
      fields.add(
        QrDetailField(
          label: _humanizeKey(k),
          value: v,
          kind: _inferKind(k, v),
        ),
      );
    }

    if (formatLabel.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Loại / Định dạng mã',
          value: formatLabel,
          kind: QrFieldKind.category,
        ),
      );
    }

    return QrParsedDetail(
      categoryLabel: 'QR Liên kết Web',
      fields: fields,
      isStructured: true,
    );
  }

  static QrParsedDetail? _tryParseSpecialUri(String raw, String formatLabel) {
    final lower = raw.toLowerCase();
    final fields = <QrDetailField>[];
    String? category;

    if (lower.startsWith('mailto:')) {
      final uri = Uri.tryParse(raw);
      final email = uri?.path.trim() ?? raw.substring(7).trim();
      if (email.isNotEmpty) {
        category = 'QR Email';
        fields.add(
          QrDetailField(
            label: 'Email',
            value: email,
            kind: QrFieldKind.email,
            bold: true,
          ),
        );
        final subject = uri?.queryParameters['subject']?.trim() ?? '';
        final body = uri?.queryParameters['body']?.trim() ?? '';
        if (subject.isNotEmpty) {
          fields.add(
            QrDetailField(
              label: 'Tiêu đề',
              value: subject,
              kind: QrFieldKind.info,
            ),
          );
        }
        if (body.isNotEmpty) {
          fields.add(
            QrDetailField(
              label: 'Nội dung',
              value: body,
              kind: QrFieldKind.note,
            ),
          );
        }
      }
    } else if (lower.startsWith('tel:')) {
      final phone = raw.substring(4).trim();
      if (phone.isNotEmpty) {
        category = 'QR Điện thoại';
        fields.add(
          QrDetailField(
            label: 'Số điện thoại',
            value: phone,
            kind: QrFieldKind.phone,
            bold: true,
          ),
        );
      }
    } else if (lower.startsWith('smsto:') || lower.startsWith('sms:')) {
      final rest = raw.substring(raw.indexOf(':') + 1);
      final parts = rest.split(':');
      final phone = parts.first.trim();
      final msg = parts.length > 1 ? parts.sublist(1).join(':').trim() : '';
      if (phone.isNotEmpty) {
        category = 'QR Tin nhắn SMS';
        fields.add(
          QrDetailField(
            label: 'Số điện thoại',
            value: phone,
            kind: QrFieldKind.phone,
            bold: true,
          ),
        );
        if (msg.isNotEmpty) {
          fields.add(
            QrDetailField(
              label: 'Nội dung tin nhắn',
              value: msg,
              kind: QrFieldKind.note,
            ),
          );
        }
      }
    } else if (lower.startsWith('geo:')) {
      final coords = raw.substring(4).split('?').first.split(',');
      if (coords.length >= 2) {
        category = 'QR Tọa độ';
        fields.add(
          QrDetailField(
            label: 'Vĩ độ (Latitude)',
            value: coords[0].trim(),
            kind: QrFieldKind.location,
            bold: true,
          ),
        );
        fields.add(
          QrDetailField(
            label: 'Kinh độ (Longitude)',
            value: coords[1].trim(),
            kind: QrFieldKind.location,
            bold: true,
          ),
        );
      }
    }

    if (category == null || fields.isEmpty) return null;
    if (formatLabel.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Loại / Định dạng mã',
          value: formatLabel,
          kind: QrFieldKind.category,
        ),
      );
    }
    return QrParsedDetail(
      categoryLabel: category,
      fields: fields,
      isStructured: true,
    );
  }

  static QrParsedDetail? _tryParseMultiline(String raw, String formatLabel) {
    final lines = raw
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (lines.length < 2) return null;

    final fields = <QrDetailField>[];
    int unlabeledIdx = 1;
    for (final line in lines) {
      final kv = _splitKeyValue(line);
      if (kv != null) {
        fields.add(
          QrDetailField(
            label: _humanizeKey(kv.key),
            value: kv.value,
            kind: _inferKind(kv.key, kv.value),
            bold: fields.isEmpty,
          ),
        );
      } else {
        fields.add(
          QrDetailField(
            label: 'Thông tin ${unlabeledIdx++}',
            value: line,
            kind: _inferKind('', line),
            bold: fields.isEmpty,
          ),
        );
      }
    }

    if (formatLabel.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Loại / Định dạng mã',
          value: formatLabel,
          kind: QrFieldKind.category,
        ),
      );
    }

    return QrParsedDetail(
      categoryLabel: 'Thông tin mã QR',
      fields: fields,
      isStructured: true,
    );
  }

  static QrParsedDetail? _tryParsePipeDelimited(
    String raw,
    String formatLabel,
  ) {
    final normalized = raw.replaceAll('｜', '|').replaceAll('¦', '|');
    if (!normalized.contains('|')) return null;

    final parts = normalized
        .split('|')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parts.length < 2) return null;

    final fields = <QrDetailField>[];
    int idx = 1;
    for (final part in parts) {
      final kv = _splitKeyValue(part);
      if (kv != null) {
        fields.add(
          QrDetailField(
            label: _humanizeKey(kv.key),
            value: kv.value,
            kind: _inferKind(kv.key, kv.value),
            bold: fields.isEmpty,
          ),
        );
      } else {
        fields.add(
          QrDetailField(
            label: 'Thông tin ${idx++}',
            value: part,
            kind: _inferKind('', part),
            bold: fields.isEmpty,
          ),
        );
      }
    }

    if (formatLabel.isNotEmpty) {
      fields.add(
        QrDetailField(
          label: 'Loại / Định dạng mã',
          value: formatLabel,
          kind: QrFieldKind.category,
        ),
      );
    }

    return QrParsedDetail(
      categoryLabel: 'Thông tin mã QR',
      fields: fields,
      isStructured: true,
    );
  }

  static QrParsedDetail? _tryParseSemicolonKeyValue(
    String raw,
    String formatLabel,
  ) {
    if (!raw.contains(';')) return null;
    final parts = raw
        .split(';')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parts.length < 2) return null;

    final parsedPairs = <({String key, String value})>[];
    for (final part in parts) {
      final kv = _splitKeyValue(part);
      if (kv == null) return null;
      parsedPairs.add(kv);
    }

    final fields = <QrDetailField>[
      for (int i = 0; i < parsedPairs.length; i++)
        QrDetailField(
          label: _humanizeKey(parsedPairs[i].key),
          value: parsedPairs[i].value,
          kind: _inferKind(parsedPairs[i].key, parsedPairs[i].value),
          bold: i == 0,
        ),
      if (formatLabel.isNotEmpty)
        QrDetailField(
          label: 'Loại / Định dạng mã',
          value: formatLabel,
          kind: QrFieldKind.category,
        ),
    ];

    return QrParsedDetail(
      categoryLabel: 'Thông tin mã QR',
      fields: fields,
      isStructured: true,
    );
  }

  static ({String key, String value})? _splitKeyValue(String segment) {
    final trimmed = segment.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return null;
    }

    final colonIdx = trimmed.indexOf(':');
    final eqIdx = trimmed.indexOf('=');
    int sepIdx = -1;
    if (colonIdx > 0 && (eqIdx == -1 || colonIdx < eqIdx)) {
      sepIdx = colonIdx;
    } else if (eqIdx > 0) {
      sepIdx = eqIdx;
    }
    if (sepIdx <= 0 || sepIdx > 40) return null;

    final key = trimmed.substring(0, sepIdx).trim();
    final val = trimmed.substring(sepIdx + 1).trim();
    if (key.isEmpty || val.isEmpty) return null;
    if (RegExp(r'^\d+$').hasMatch(key)) return null;
    return (key: key, value: val);
  }

  static List<String> _splitEscaped(String input, String delimiter) {
    final parts = <String>[];
    final buf = StringBuffer();
    bool escaped = false;
    for (int i = 0; i < input.length; i++) {
      final ch = input[i];
      if (escaped) {
        buf.write('\\');
        buf.write(ch);
        escaped = false;
        continue;
      }
      if (ch == '\\') {
        escaped = true;
        continue;
      }
      if (ch == delimiter) {
        if (buf.isNotEmpty) parts.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) parts.add(buf.toString());
    return parts;
  }

  static String _unescapeQrValue(String value) {
    return value
        .replaceAll(r'\;', ';')
        .replaceAll(r'\:', ':')
        .replaceAll(r'\,', ',')
        .replaceAll(r'\"', '"')
        .replaceAll(r'\\', r'\');
  }

  static String _humanizeKey(String rawKey) {
    final normalized = rawKey.trim().toLowerCase().replaceAll(RegExp(r'[\s_\-.]+'), '');
    switch (normalized) {
      case 'name':
      case 'fullname':
      case 'displayname':
      case 'hoten':
      case 'hovaten':
        return 'Họ và tên';
      case 'cccd':
      case 'cmnd':
      case 'idnumber':
      case 'identitynumber':
      case 'socccd':
      case 'sogiayto':
        return 'Số giấy tờ';
      case 'dob':
      case 'dateofbirth':
      case 'birthday':
      case 'ngaysinh':
        return 'Ngày sinh';
      case 'gender':
      case 'sex':
      case 'gioitinh':
        return 'Giới tính';
      case 'phone':
      case 'tel':
      case 'mobile':
      case 'sdt':
      case 'sodienthoai':
        return 'Số điện thoại';
      case 'email':
      case 'mail':
        return 'Email';
      case 'address':
      case 'diachi':
      case 'residence':
      case 'noithuongtru':
        return 'Địa chỉ';
      case 'amount':
      case 'total':
      case 'sotien':
        return 'Số tiền';
      case 'note':
      case 'ghichu':
      case 'memo':
      case 'description':
      case 'noidung':
        return 'Ghi chú';
      case 'room':
      case 'phong':
      case 'sophong':
        return 'Số phòng';
      case 'code':
      case 'bookingcode':
      case 'reservation':
      case 'ma':
        return 'Mã';
      case 'bank':
      case 'nganhang':
        return 'Ngân hàng';
      case 'account':
      case 'stk':
      case 'sotaikhoan':
        return 'Số tài khoản';
      case 'url':
      case 'link':
      case 'website':
        return 'Liên kết';
      default:
        final trimmed = rawKey.trim();
        if (trimmed.isEmpty) return 'Thông tin';
        return trimmed[0].toUpperCase() + trimmed.substring(1);
    }
  }

  static QrFieldKind _inferKind(String key, String value) {
    final k = key.toLowerCase();
    final v = value.toLowerCase();
    if (v.startsWith('http://') || v.startsWith('https://')) {
      return QrFieldKind.link;
    }
    if (k.contains('email') || k.contains('mail') || RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value)) {
      return QrFieldKind.email;
    }
    if (k.contains('phone') || k.contains('tel') || k.contains('sdt') || k.contains('mobile')) {
      return QrFieldKind.phone;
    }
    if (k.contains('name') || k.contains('ten')) {
      return QrFieldKind.person;
    }
    if (k.contains('date') || k.contains('dob') || k.contains('ngay') ||
        RegExp(r'^\d{1,2}[/\-.]\d{1,2}[/\-.]\d{4}$').hasMatch(value)) {
      return QrFieldKind.date;
    }
    if (k.contains('amount') || k.contains('tien') || k.contains('price')) {
      return QrFieldKind.money;
    }
    if (k.contains('bank') || k.contains('nganhang')) {
      return QrFieldKind.bank;
    }
    if (k.contains('account') || k.contains('stk')) {
      return QrFieldKind.account;
    }
    if (k.contains('addr') || k.contains('diachi')) {
      return QrFieldKind.address;
    }
    if (k.contains('note') || k.contains('ghichu') || k.contains('noidung')) {
      return QrFieldKind.note;
    }
    if (k.contains('id') || k.contains('cccd') || k.contains('code') || k.contains('ma')) {
      return QrFieldKind.code;
    }
    return QrFieldKind.info;
  }
}
