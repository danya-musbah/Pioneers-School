export const schoolProfile = {
  name: "مدرسة رواد العلم الأولى للتعليم الحديث",
  shortName: "رواد العلم",
  slogan: "تعليمٌ يفتح العقول ويصقل القيم",
  phone: "092-4444078",
  phoneCountryCode: "218",
  phoneCountryCode: "218",
  email: "hsn324367@gmail.com",
  address: "تاجوراء، طرابلس، ليبيا",
  mapUrl:
    "https://maps.google.com/?q=%D8%AA%D8%A7%D8%AC%D9%88%D8%B1%D8%A7%D8%A1%20%D8%B7%D8%B1%D8%A7%D8%A8%D9%84%D8%B3",
  website: "#",
  vision:
    "تتمحور رؤية المدرسة حول بناء طالبٍ متوازنٌ معرفيًّا، أخلاقيًّا، ووجدانيًّا، قادرٍ على الإبداع والتعلم المستمر.",
  mission:
    "تجعل المدرسة من التعلم تجربةً محفزةً، تدعم الطموح والابداع، وتغرس القيم الوطنية والإنسانية في كل طالب.",
  values: [
    "التفوق العلمي",
    "الانضباط",
    "الاحترام",
    "الابتكار",
    "الهوية الوطنية",
  ],
  stages: [
    {
      name: "روضة",
      code: "KG",
      detail: "رحلة تعليمية لطفية تدعم النمو الاجتماعي واللغوي والحركي.",
    },
    {
      name: "تمهيدي",
      code: "PREP",
      detail: "تجربة تهيئة ذكية توازن بين اللعب والتعلم.",
    },
    {
      name: "ابتدائي",
      code: "PRIMARY",
      detail: "منهج متكامل يوازن بين اللغة والرياضيات والمهارات.",
    },
    {
      name: "إعدادي",
      code: "PREPARATORY",
      detail: "تحضير أكاديمي قوي للمرحلة الثانوية ومسارات المستقبل.",
    },
  ],
  services: [
    "دعم تطوّر الطالب أكاديميًّا ومهاريًّا",
    "تواصل شفاف مع الأسرة عبر المنصة",
    "متابعة حضور، نتائج، ورسوم في وقت واحد",
    "بيئة آمنة وداعمة للتعلم",
  ],
  highlights: [
    "خطة تعليمية متكاملة",
    "تجربة مدرسية مشوقة",
    "متابعة أولياء الأمور",
    "منصات تعليمية مدعومة",
  ],
};

export const publicSections = [
  { id: "school", title: "المدرسة" },
  { id: "portal-features", title: "بوابة الطالب" },
  { id: "journey", title: "طريقة الاستخدام" },
  { id: "stages", title: "المراحل" },
  { id: "faq", title: "أسئلة شائعة" },
];

export const localPageCards = [
  { label: "ملخصي", icon: "layout-dashboard", page: "home" },
  { label: "ملفي", icon: "user-round", page: "profile" },
  { label: "الحضور", icon: "calendar-check", page: "attendance" },
  {
    label: "النتائج الدراسية",
    icon: "chart-no-axes-column-increasing",
    page: "results",
  },
  { label: "الرسوم", icon: "wallet", page: "fees" },
  { label: "الجدول", icon: "calendar-days", page: "timetable" },
  { label: "الروابط", icon: "link-2", page: "platforms" },
];

export const decorativeStickers = [
  "assets/icons/i1.png",
  "assets/icons/i3.png",
  "assets/icons/i4.png",
  "assets/icons/i10.png",
  "assets/icons/i16.png",
];

export const studentFloatingIcons = Object.freeze({
  welcome: "assets/icons/i21.png",
  schedule: "assets/icons/i20.png",
  achievement: "assets/icons/i23.png",
  contact: "assets/icons/i25.png",
});

export const schoolIconConstellations = Object.freeze({
  school: ["i2.png", "i5.png", "i6.png", "i7.png", "i8.png"].map(
    (icon) => `assets/icons/${icon}`,
  ),
  portal: ["i9.png", "i11.png", "i12.png", "i13.png", "i14.png"].map(
    (icon) => `assets/icons/${icon}`,
  ),
  journey: [
    "i15.png",
    "i17.png",
    "i18.png",
    "i19.png",
    "i22.png",
    "i24.png",
  ].map((icon) => `assets/icons/${icon}`),
  stages: [
    "i26.png",
    "i27.png",
    "i28.png",
    "i30.png",
    "i31.png",
    "i32.png",
  ].map((icon) => `assets/icons/${icon}`),
});
