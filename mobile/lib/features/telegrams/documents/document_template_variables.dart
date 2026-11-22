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
