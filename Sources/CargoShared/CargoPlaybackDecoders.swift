import CargoRemoteKit
import CoreMedia
import VideoToolbox

extension CargoPlaybackCapabilities {
    /// What the AVPlayer of this device decodes. iPhone and Apple TV send it
    /// with every playback session request, so the resident copies HEVC and
    /// Dolby Digital instead of transcoding them (cargo#433).
    ///
    /// - HEVC: the hardware decoder. Apple TV HD has none and gets the
    ///   transcode, as before.
    /// - Main 10: every device with an HEVC hardware decoder that runs the
    ///   26 releases decodes 10-bit HEVC.
    /// - Dolby Digital: AVPlayer decodes AC3 and EAC3 on iPhone and passes
    ///   them to the receiver on Apple TV.
    /// - Dolby Vision: the `dvh1` hardware decoder (cargo#441). AVPlayer maps
    ///   Dolby Vision to the display, also when the TV or screen shows only
    ///   HDR10 or SDR. Without it, profile 5 is transcoded as before.
    static var thisDevice: CargoPlaybackCapabilities {
        let hevc = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let dolbyVision = hevc && VTIsHardwareDecodeSupported(kCMVideoCodecType_DolbyVisionHEVC)
        return CargoPlaybackCapabilities(hevc: hevc, hevcMain10: hevc, dolbyDigital: true, dolbyVision: dolbyVision)
    }
}
