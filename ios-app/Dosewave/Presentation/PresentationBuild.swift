enum PresentationBuild {
    #if MEDICINE_GUIDANCE
    static let medicineGuidance = true
    static let surfaceVersion = 5
    #else
    static let medicineGuidance = false
    static let surfaceVersion = 4
    #endif
}
