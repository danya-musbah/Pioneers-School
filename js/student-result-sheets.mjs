function text(value) {
  if (value === null || value === undefined) return "";
  const result = String(value).trim();
  return /^(null|undefined)$/i.test(result) ? "" : result;
}

function nullableNumber(value) {
  if (value === null || value === undefined || value === "") return null;
  const number = Number(value);
  if (!Number.isFinite(number)) {
    throw new TypeError("Invalid published result number");
  }
  return number;
}

function publicationKey(value) {
  return `${text(value.academic_year_id)}:${text(value.round)}`;
}

export function mapPublishedResultSheets(results, publicationStatuses) {
  if (!Array.isArray(results) || !Array.isArray(publicationStatuses)) {
    throw new TypeError("Invalid published results response");
  }

  const publishedKeys = new Set(
    publicationStatuses
      .filter((status) => status && status.status === "published")
      .map(publicationKey),
  );

  return results
    .filter(
      (result) =>
        result &&
        text(result.academic_year_id) &&
        text(result.round) &&
        publishedKeys.has(publicationKey(result)),
    )
    .map((result) => {
      if (
        !text(result.academic_year) ||
        !text(result.examination_period) ||
        !Array.isArray(result.subjects)
      ) {
        throw new TypeError("Invalid published result sheet");
      }

      return {
        academicYearId: text(result.academic_year_id),
        academicYear: text(result.academic_year),
        round: text(result.round),
        examinationPeriod: text(result.examination_period),
        publishedAt: text(result.published_at),
        studentName: text(result.student_name),
        studentNumber: text(result.student_number),
        grade: text(result.grade_name),
        className: text(result.class),
        totalScore: nullableNumber(result.total_score),
        maxTotal: nullableNumber(result.max_total),
        average: nullableNumber(result.average),
        percentage: nullableNumber(result.percentage),
        gradeLabel: text(result.grade_label),
        decision: text(result.decision),
        subjects: result.subjects.map((subject) => {
          if (!subject || typeof subject !== "object") {
            throw new TypeError("Invalid published result subject");
          }
          return {
            name: text(subject.subject),
            courseworkScore: nullableNumber(subject.coursework_score),
            finalExamScore: nullableNumber(subject.final_exam_score),
            totalScore: nullableNumber(subject.total_score),
            maxScore: nullableNumber(subject.max_score),
            percentage: nullableNumber(subject.percentage),
            grade: text(subject.grade),
            decision: text(subject.decision),
          };
        }),
      };
    });
}

export function resultPublicationKey(academicYearId, round) {
  return `${text(academicYearId)}:${text(round)}`;
}

export function resultPdfFilename(sheet) {
  const safePart = (value) =>
    text(value)
      .replace(/[^\p{L}\p{N}_-]+/gu, "_")
      .replace(/^_+|_+$/g, "");
  const student = safePart(sheet.studentName) || "Student";
  const year = safePart(sheet.academicYear) || "Academic_Year";
  return `Result_${student}_${year}.pdf`;
}
