import { describe, expect, it } from "vitest";
import {
  findUnknownDocumentTemplateVariables,
  renderDocumentTemplate,
} from "./documentTemplateVariables";

const values = {
  organization: "قيادة الأمن الداخلي",
  date: "2026/11/22",
  number: "١٢٣",
  subject: "تنظيم العمل",
};

describe("renderDocumentTemplate", () => {
  it("replaces the supported document variables", () => {
    expect(
      renderDocumentTemplate(
        "{{organization}} - {{date}} - {{number}} - {{subject}}",
        values
      )
    ).toBe("قيادة الأمن الداخلي - 2026/11/22 - ١٢٣ - تنظيم العمل");
  });

  it("accepts whitespace around variable names and repeats", () => {
    expect(
      renderDocumentTemplate("{{ organization }} / {{organization}}", values)
    ).toBe("قيادة الأمن الداخلي / قيادة الأمن الداخلي");
  });

  it("preserves unknown placeholders for template validation", () => {
    expect(renderDocumentTemplate("{{unknown}} {{subject}}", values)).toBe(
      "{{unknown}} تنظيم العمل"
    );
  });

  it("preserves Arabic text, line breaks, and literal characters", () => {
    const template = "إلى: {{organization}}\nالموضوع: {{subject}}\n<ملاحظة>";
    expect(renderDocumentTemplate(template, values)).toBe(
      "إلى: قيادة الأمن الداخلي\nالموضوع: تنظيم العمل\n<ملاحظة>"
    );
  });

  it("does not mutate the caller's variable object", () => {
    const before = { ...values };
    renderDocumentTemplate("{{number}}", values);
    expect(values).toEqual(before);
  });
});

describe("findUnknownDocumentTemplateVariables", () => {
  it("returns unique unknown names in first-seen order", () => {
    expect(
      findUnknownDocumentTemplateVariables(
        "{{custom}} {{subject}} {{ custom }} {{department}} {{organization}}"
      )
    ).toEqual(["custom", "department"]);
  });

  it("returns an empty list when all placeholders are supported", () => {
    expect(
      findUnknownDocumentTemplateVariables(
        "{{organization}} {{date}} {{number}} {{subject}}"
      )
    ).toEqual([]);
  });

  it("does not treat ordinary braces or empty placeholders as variables", () => {
    expect(findUnknownDocumentTemplateVariables("{x} {{ }} {{}}")).toEqual([]);
  });
});
