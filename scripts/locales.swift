import Foundation
import Speech

print("macOS", ProcessInfo.processInfo.operatingSystemVersionString)
func ids(_ l: [Locale]) -> String { l.map { $0.identifier(.bcp47) }.sorted().joined(separator: " ") }
if #available(macOS 26.0, *) {
    print("SpeechTranscriber available:", SpeechTranscriber.isAvailable)
    print("SpeechTranscriber:", ids(await SpeechTranscriber.supportedLocales))
    print("DictationTranscriber:", ids(await DictationTranscriber.supportedLocales))
}
print("SFSpeechRecognizer:", ids(Array(SFSpeechRecognizer.supportedLocales())))
print("vi on-device (SF):", SFSpeechRecognizer(locale: Locale(identifier: "vi-VN"))?.supportsOnDeviceRecognition ?? false)
