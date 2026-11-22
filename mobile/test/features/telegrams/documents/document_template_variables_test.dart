import 'package:flutter_test/flutter_test.dart';
import 'package:police_telegrams/features/telegrams/documents/document_template_variables.dart';

void main() {
  const values = DocumentTemplateVariables(
    organization: 'قيادة الأمن الداخلي',
    date: '2026/11/22',
    number: '١٢٣',
    subject: 'تنظيم العمل',
  );

  group('renderDocumentTemplate', () {
    test('replaces the supported document variables', () {
      expect(
        renderDocumentTemplate(
          '{{organization}} - {{date}} - {{number}} - {{subject}}',
          values,
        ),
        'قيادة الأمن الداخلي - 2026/11/22 - ١٢٣ - تنظيم العمل',
      );
    });

    test('accepts whitespace around variable names and repeats', () {
      expect(
        renderDocumentTemplate(
          '{{ organization }} / {{organization}}',
          values,
        ),
        'قيادة الأمن الداخلي / قيادة الأمن الداخلي',
      );
    });

    test('preserves unknown placeholders for template validation', () {
      expect(
        renderDocumentTemplate('{{unknown}} {{subject}}', values),
        '{{unknown}} تنظيم العمل',
      );
    });

    test('preserves Arabic text, line breaks, and literal characters', () {
      expect(
        renderDocumentTemplate(
          'إلى: {{organization}}\nالموضوع: {{subject}}\n<ملاحظة>',
          values,
        ),
        'إلى: قيادة الأمن الداخلي\nالموضوع: تنظيم العمل\n<ملاحظة>',
      );
    });
  });
}
