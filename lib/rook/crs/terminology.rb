# frozen_string_literal: true

module Rook
  module Crs
    # Code sets the trio measures reference. Targets CRS 26.0; hand-seeded from
    # the v25 evidence. The CRS 26.0 text changes no code list for the encoded
    # measures (see the dossiers' CRS 26.0 delta). Keyed by the BGP
    # taxonomy name each encodes (the join key to the published spec and the M
    # source — see docs/measures/). INTERIM, limited to what the trio needs; the
    # taxonomy extraction pipeline (#83–#85) replaces these with full ValueSets
    # resolved through Rook::ValueSetResolver. Wildcard families (ICD-10
    # "E10.*") match by prefix, mirroring the spec's range notation.
    module Terminology
      ICD10 = "http://hl7.org/fhir/sid/icd-10-cm"
      SNOMED = "http://snomed.info/sct"
      LOINC = "http://loinc.org"
      CPT = "http://www.ama-assn.org/go/cpt"
      CVX = "http://hl7.org/fhir/sid/cvx"
      ICD9 = "http://hl7.org/fhir/sid/icd-9-cm"

      IHS_BENEFICIARY_EXT = "https://terminology.lakeraven.com/StructureDefinition/ihs-beneficiary-class"
      GPRA_COMMUNITY_EXT = "https://terminology.lakeraven.com/StructureDefinition/gpra-community"
      # DEMO/test patient flag (CRS 26.0 §1.2.1,
      # docs/measures/evidence/crs-v26/spec/populations.txt): membership in the
      # RPMS Demo/Test Patient Search Template (DPST), carried as valueBoolean.
      # The adapter resolves DPST membership; Rook only reads the flag.
      # Provisional (see docs/measures/fhir-mapping.md).
      DEMO_PATIENT_EXT = "https://terminology.lakeraven.com/StructureDefinition/rpms-demo-patient"
      CLINIC_CODE_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-clinic-code"
      MEASUREMENT_TYPE_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/rpms-measurement-type"
      BH_EXAM_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/bh-exam"
      BH_EXAM_RESULT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/bh-exam-result"
      BHS_PROBLEM_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/bhs-problem-code"
      RPMS_DENTAL_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/rpms-dental-ada"
      PCC_EXAM_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/pcc-exam"
      # Supplemental-fact Observations (rook#255): code.coding in this system
      # names the fact (beneficiary-class, gpra-community, clinic-code).
      SUPPLEMENTAL_FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
      # The beneficiary-class fact's valueCodeableConcept coding system.
      BENEFICIARY_CLASS_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
      IMMUNIZATION_CONTRAINDICATION_SYSTEM =
        "https://terminology.lakeraven.com/CodeSystem/rpms-immunization-contraindication"
      ALLERGY_CLINICAL_SYSTEM = "http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical"
      ALLERGY_VERIFICATION_SYSTEM = "http://terminology.hl7.org/CodeSystem/allergyintolerance-verification"
      PCC_REFUSAL_REASON_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason"

      # [SURVEILLANCE DIABETES]: ICD-10 E10.* through E13.* (§2.1.2.5).
      DIABETES_ICD10_PREFIXES = %w[E10 E11 E12 E13].freeze

      # [BGP HYPERTENSION DXS]: ICD-10 I10 (§2.6.2.5).
      HYPERTENSION_ICD10 = %w[I10].freeze

      # [BGP HGBA1C LOINC CODES] (§2.1.2.5).
      A1C_LOINC = %w[17855-8 17856-6 41995-2 4547-6 4548-4 4549-2 71875-9 96595-4].freeze

      # A1c BAND CPTs — the only CPT evidence the M selection collects as a
      # resulted candidate (M-verified: the HGBA1C^BGPXD2 CPT loop queries
      # exactly these four). Non-band codes from [BGP HGBA1C CPTS] (83036,
      # 83037, 3047F) mark "documented" via a fallback the M pass has not
      # read yet (HCPT) — open question, not implemented.
      A1C_CPT_POOR = %w[3046F].freeze              # > 9
      A1C_CPT_GOOD = %w[3044F 3051F].freeze        # counts in < 8
      A1C_CPT_BANDS = %w[3044F 3046F 3051F 3052F].freeze

      # [BGP ESRD PMS DXS] — trio subset; full set arrives with #83.
      ESRD_ICD10 = %w[I12.0 I13.11 I13.2 N18.5 N18.6 N19 Z48.22 Z91.15 Z94.0 Z99.2].freeze
      ESRD_ICD10_PREFIXES = %w[Z49].freeze

      # Pregnancy status (Reproductive Factors mapping — see fhir-mapping.md).
      PREGNANCY_STATUS_LOINC = "82810-3"
      PREGNANT_SNOMED = "77386006"

      # [BGP DEPRESSION SCRN DXS]: ICD-10 Z13.3* (§2.5.4.5).
      DEPRESSION_SCREEN_ICD10_PREFIXES = %w[Z13.3].freeze

      # [BGP DEPRESSION SCREEN CPTS] (§2.5.4.5).
      DEPRESSION_SCREEN_CPTS = %w[1220F 3725F G0444].freeze

      # [BGP MOOD DISORDERS] — trio subset of the family list (§2.5.4.5);
      # full enumeration arrives with #83.
      MOOD_DISORDER_ICD10_PREFIXES = %w[F30 F31 F32 F33 F34 F39 F43.21 F43.23].freeze

      # PHQ-9 total score LOINC; RPMS measurement-type codes per fhir-mapping.
      PHQ9_LOINC = "44261-6"
      DEPRESSION_MEASUREMENT_TYPES = %w[PHQ9 PHQT EPDS].freeze

      # -- Dental (§2.2; rook#121; M: CRS 26.0 BGP0D211, BGP0D3, BGP0D3A) -----
      # The lists are the §2.2 text. The CRS twin's taxonomies match them exactly
      # except [BGP TOPICAL FLUORIDE ADA CODES], which holds other ADA pointers;
      # Rook keeps the published §2.2.3.5 list (docs/measures/dental.md, open
      # question 1, #150).

      # IHS Dental Tracking codes 0000 and 0190: arms 1 and 2 of
      # DENTSRVD^BGP0D211 (§2.2.1.5).
      DENTAL_VISIT_TRACKING_CODES = %w[0000 0190].freeze

      # PCC exam code 30: arm 4 of DENTSRVD^BGP0D211 (`LAST EXAM 30`).
      DENTAL_EXAM_CODE = "30"

      # [BGP DENTAL VISIT DXS]: ICD-10 POVs, arm 5 of DENTSRVD^BGP0D211
      # (LASTDX^BGP0UTL1; §2.2.1.5).
      DENTAL_VISIT_DXS = %w[Z01.20 Z01.21 Z13.84 Z29.3].freeze

      # [BGP DENTAL VISIT CPT CODES] (CPT^BGP0DU; §2.2.1.5): D0110–D0390,
      # D0415–D9952, D9970–D9974, D9995, D9996, D9999.
      DENTAL_VISIT_CPT_RANGES = [ 110..390, 415..9952, 9970..9974, 9995..9996, 9999..9999 ].freeze

      # DVADA^BGP0D211 ranges (the M, which matches the §2.2.1.5 prose list).
      # Numeric RPMS Dental/ADA codes: 110–390, 415–471, 601–603, 999–9974,
      # 9995, 9996, 9999.
      DVADA_NUMERIC_RANGES = [ 110..390, 415..471, 601..603, 999..9974, 9995..9996, 9999..9999 ].freeze
      # D-codes: D0120–D0389, D0415–D0470, D0701–D0804, D0999–D9974, D9995,
      # D9996, D9999.
      DVADA_D_RANGES = [ 120..389, 415..470, 701..804, 999..9974, 9995..9996, 9999..9999 ].freeze

      # SEAL/SEALR^BGP0D3A: RPMS Dental/ADA sealant codes (§2.2.2.5).
      SEALANT_ADA_CODES = %w[1351 1352 1353 D1351 D1352 D1353].freeze
      # SEAL/SEALR^BGP0D3A: CPT sealant codes (§2.2.2.5).
      SEALANT_CPT_CODES = %w[D1351 D1352 D1353].freeze
      # IHS Dental Tracking code 0007, read by SEALDEV^BGP0D3A over the 1,096
      # days (FMADD(BGPEDATE,-1096)) ending at the period end; the prose says
      # "past three years" and M wins.
      SEALANT_TRACKING_CODE = "0007"
      SEALANT_TRACKING_DAYS = 1096

      # [BGP TOPICAL FLUORIDE ADA CODES] (TF^BGP0D3A; §2.2.3.5). TF also
      # hard-codes D1201, D1203, D1204, D1205, D1206, D1208, 1354 and D5986
      # but reads them with $$VAL^XBDIQ1(9999999.31,Y,.01), Y being the V
      # DENTAL entry number and not the ADA pointer: Rook does not encode that
      # arm (fail closed), so V DENTAL 1354 and D1201–D1205 do not count.
      FLUORIDE_ADA_CODES = %w[1201 1203 1204 1205 1206 1208 5986 D1206 D1208 D1354 D5986].freeze
      # [BGP CPT TOPICAL FLUORIDE] (TF^BGP0D3A; §2.2.3.5).
      FLUORIDE_CPT_CODES = %w[D1201 D1203 D1204 D1205 D1206 D1208 D5986 99188 0792T].freeze
      # [BGP TOPICAL FLUORIDE DXS] (TF^BGP0D3A; §2.2.3.5).
      FLUORIDE_DXS = %w[Z29.3].freeze

      # -- Influenza (§2.3.1; rook#256; M: CRS 26.0 BGP0D3, BGP0D37, BGP0UTL1) --
      # The lists are the §2.3.1.5 text, not the CRS twin's taxonomy, which
      # adds CVX 338 to [BGP FLU IZ CVX CODES] (docs/measures/influenza.md).

      # [BGP FLU IZ CVX CODES] (§2.3.1.5).
      INFLUENZA_CVX_CODES = %w[
        15 16 88 111 123 125 126 127 128 135 140 141 144 149 150 151 153 155
        158 160 161 166 168 171 185 186 194 197 200 201 202 205 231 320 333
      ].freeze

      # [BGP CPT FLU] (§2.3.1.5): 90630, 90653-90664, 90666, 90668, 90672-90674,
      # 90682, 90685-90689, 90694, 90724, 90756, G0008, G8108, Q2034-Q2039.
      INFLUENZA_CPT_CODES = (
        %w[90630] + ("90653".."90664").to_a + %w[90666 90668] + ("90672".."90674").to_a +
        %w[90682] + ("90685".."90689").to_a + %w[90694 90724 90756 G0008 G8108] +
        ("Q2034".."Q2039").to_a
      ).freeze

      # [BGP FLU IZ DXS]: the old ICD-9 POVs (§2.3.1.5).
      INFLUENZA_ICD9_DXS = %w[V04.8 V04.81].freeze

      module_function

      def diabetes_code?(system, code)
        system == ICD10 && DIABETES_ICD10_PREFIXES.any? { |p| code.to_s.start_with?(p) }
      end

      def hypertension_code?(system, code)
        system == ICD10 && HYPERTENSION_ICD10.include?(code)
      end

      def esrd_code?(system, code)
        system == ICD10 &&
          (ESRD_ICD10.include?(code) || ESRD_ICD10_PREFIXES.any? { |p| code.to_s.start_with?(p) })
      end

      def mood_disorder_code?(system, code)
        system == ICD10 && MOOD_DISORDER_ICD10_PREFIXES.any? { |p| code.to_s.start_with?(p) }
      end

      def depression_screen_pov?(system, code)
        system == ICD10 && DEPRESSION_SCREEN_ICD10_PREFIXES.any? { |p| code.to_s.start_with?(p) }
      end

      def a1c_lab_code?(system, code)
        system == LOINC && A1C_LOINC.include?(code)
      end

      def depression_measurement?(system, code)
        (system == LOINC && code == PHQ9_LOINC) ||
          (system == MEASUREMENT_TYPE_SYSTEM && DEPRESSION_MEASUREMENT_TYPES.include?(code))
      end

      # CPT^BGP0DU over [BGP DENTAL VISIT CPT CODES]: D plus four digits.
      def dental_visit_cpt?(code)
        d_code_in?(code, DENTAL_VISIT_CPT_RANGES)
      end

      # DVADA^BGP0D211: an RPMS Dental/ADA code, numeric or D-prefixed, in the
      # accepted ranges. Anything else does not qualify.
      def dvada_code?(code)
        text = code.to_s
        if (match = /\A\d+\z/.match(text))
          DVADA_NUMERIC_RANGES.any? { |range| range.cover?(match[0].to_i) }
        else
          d_code_in?(text, DVADA_D_RANGES)
        end
      end

      def dental_visit_dx?(system, code)
        system == ICD10 && DENTAL_VISIT_DXS.include?(code)
      end

      def fluoride_dx?(system, code)
        system == ICD10 && FLUORIDE_DXS.include?(code)
      end

      def influenza_cvx?(system, code)
        system == CVX && code.is_a?(String) && INFLUENZA_CVX_CODES.include?(code)
      end

      def influenza_cpt?(system, code)
        system == CPT && code.is_a?(String) && INFLUENZA_CPT_CODES.include?(code)
      end

      def influenza_dx?(system, code)
        system == ICD9 && code.is_a?(String) && INFLUENZA_ICD9_DXS.include?(code)
      end

      def d_code_in?(code, ranges)
        match = /\AD(\d{4})\z/.match(code.to_s)
        !match.nil? && ranges.any? { |range| range.cover?(match[1].to_i) }
      end
    end
  end
end
