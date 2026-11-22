/// Values available to a Wathaeqi document template.
class DocumentTemplateVariables {
  const DocumentTemplateVariables({
    required this.organization,
    required this.date,
    required this.number,
    required this.subject,
  });

  final String organization;
  final String date;
  final String number;
  final String subject;

  String valueFor(String name) => switch (name) {
    'organization' => organization,
    'date' => date,
    'number' => number,
    'subject' => subject,
    _ => throw ArgumentError.value(name, 'name', 'Unknown document variable'),
  };
}

const supportedDocumentTemplateVariables = <String>{
  'organization',
  'date',
  'number',
  'subject',
};

/// Replaces supported placeholders in plain text and preserves unknown ones.
///
/// This function deliberately does not HTML-escape the result. Encode values
/// for the destination context before inserting them into generated HTML.
String renderDocumentTemplate(
  String template,
  DocumentTemplateVariables variables,
) {
  final tokenPattern = RegExp(
    r'\{\{\s*(organization|date|number|subject)\s*\}\}',
  );
  return template.replaceAllMapped(
    tokenPattern,
    (match) => variables.valueFor(match.group(1)!),
  );
}

/// Returns unique, trimmed unsupported placeholder names in first-seen order.
List<String> findUnknownDocumentTemplateVariables(String template) {
  final tokenPattern = RegExp(r'\{\{\s*([^{}]+?)\s*\}\}');
  final unknown = <String>{};

  for (final match in tokenPattern.allMatches(template)) {
    final name = match.group(1)!.trim();
    if (name.isNotEmpty &&
        !supportedDocumentTemplateVariables.contains(name)) {
      unknown.add(name);
    }
  }

  return unknown.toList(growable: false);
}
