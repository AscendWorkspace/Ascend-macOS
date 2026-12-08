import Vision

/// One request reused on the serial inference queue. Shoulder/body detection must
/// not veto a visible face in the close framing of a laptop webcam.
final class FacePresenceDetector {
  private let request = VNDetectFaceRectanglesRequest()
  func detect(in handler: VNImageRequestHandler) throws -> PresenceObservation {
    try handler.perform([request])
    var firstFace: VNFaceObservation?
    for face in request.results ?? [] where face.confidence >= 0.5 {
      if firstFace != nil { return .multipleFaces }
      firstFace = face
    }
    guard let face = firstFace else { return .noFace }
    return .face(face.boundingBox)
  }
}
