import Foundation
import Photos
import os.log
import SwiftUI
import UniformTypeIdentifiers

func determineAuthorizationStatus() -> PHAuthorizationStatus {
    var authorizationStatus = PHAuthorizationStatus.notDetermined
    authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
    return authorizationStatus
}

// Calls completion with whether saving is allowed, after prompting if needed.
func ensurePhotoAuthorization(_ completion: @escaping (Bool) -> Void) {
    switch determineAuthorizationStatus() {
    case .authorized, .limited:
        completion(true)
    case .notDetermined:
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            os_log("%{public}s %{public}s", log: .default, "Authorization result:", String(describing: status));
            completion(status == .authorized || status == .limited)
        }
    default:
        completion(false)
    }
}

// Saves the raw bytes so animated gifs keep their frames; UIImage would flatten them.
func writeGifToPhotoAlbum(data: Data, showToast: Binding<Int>) {
    PHPhotoLibrary.shared().performChanges({
        let options = PHAssetResourceCreationOptions()
        options.uniformTypeIdentifier = UTType.gif.identifier
        PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: options)
    }) { completed, error in
        if !completed {
            os_log("%{public}s %{public}s", log: .default, "Failed to save gif: \(String(describing: error))");
        }
        DispatchQueue.main.async {
            showToast.wrappedValue = completed ? 2 : 1
        }
    }
}

func writeToPhotoAlbum(image: UIImage) {
    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
}

func getVideoLink(post: PostContent) -> URL? {
        var fileType: String {
            return String(post.file.ext)
        }
        let isWebm = fileType == "webm";
        let isMp4 = fileType == "mp4";

        if (isWebm) {
            // Look for a webm alternative
            if(post.sample.alternates != nil && post.sample.alternates!.variants != nil) {
                // varients exist, check for mp4
                let variants = post.sample.alternates!.variants!;
                if (variants.mp4 != nil && variants.mp4!.url != nil) {
                    return URL(string: variants.mp4!.url!);
                }
            }
        }
        else if (isMp4) {
            return URL(string: post.file.url!);
        }
        return nil
    }

func downloadVideoLinkAndCreateAsset(_ videoLink: String, showToast: Binding<Int>) {
        // use guard to make sure you have a valid url
        os_log("%{public}s", log: .default, "Downloading video from link: \(videoLink)");
        guard let videoURL = URL(string: videoLink) else { 
            Task { @MainActor in
                showToast.wrappedValue = 1 // Failed to save
                os_log("%{public}s %{public}s", log: .default, "URL is invalid", videoLink);
            }
            return
        }

        guard let documentsDirectoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { 
            Task { @MainActor in
                showToast.wrappedValue = 1 // Failed to save
                os_log("%{public}s", log: .default, "Documents directory URL is invalid");
            }
            return
        }

        // set up your download task
        os_log("%{public}s %{public}s", log: .default, "Documents directory URL: \(documentsDirectoryURL)");
        os_log("%{public}s %{public}s", log: .default, "Video URL: \(videoURL)");
        os_log("%{public}s %{public}s", log: .default, "Starting download task for video");
        NetworkSession.shared.downloadTask(with: videoURL) { (location, response, error) -> Void in

        // use guard to unwrap your optional url
        guard let location = location else { 
            Task { @MainActor in
                showToast.wrappedValue = 1 // Failed to save
                os_log("%{public}s %{public}s", log: .default, "Location is nil, download failed");
            }
            return 
        }

        // create a deatination url with the server response suggested file name
        let destinationURL = documentsDirectoryURL.appendingPathComponent(response?.suggestedFilename ?? videoURL.lastPathComponent)
        os_log("%{public}s %{public}s", log: .default, "Destination URL: \(destinationURL)");

        // check if the file already exists at the destination url
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            os_log("%{public}s %{public}s", log: .default, "File already exists at destination URL, removing it");
            do {
                try FileManager.default.removeItem(at: destinationURL)
            } catch {
                Task { @MainActor in
                    showToast.wrappedValue = 1 // Failed to save
                    os_log("%{public}s %{public}s", log: .default, "Error removing existing file: \(String(describing: error))");
                }
                return
            }
        }

        do {
            // move the downloaded file to the destination url
            os_log("%{public}s %{public}s", log: .default, "Moving downloaded file to destination URL");
            try FileManager.default.moveItem(at: location, to: destinationURL)
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: destinationURL)}) { completed, error in
                    if completed {
                        os_log("%{public}s %{public}s", log: .default, "Video saved successfully to photo library");
                        Task { @MainActor in
                            showToast.wrappedValue = 2 // Success
                        }
                    } else {
                        print(error as Any)
                        os_log("%{public}s %{public}s", log: .default, "Failed to save video to photo library: \(String(describing: error))");
                        Task { @MainActor in
                            showToast.wrappedValue = 1 // Failed to save
                        }
                    }
                    do {
                        try FileManager.default.removeItem(at: destinationURL) // Clean up the temporary file
                        os_log("%{public}s %{public}s", log: .default, "Temporary file removed successfully");
                    } catch {
                        os_log("%{public}s %{public}s", log: .default, "Error removing temporary file: \(String(describing: error))");
                    }
                }

        } catch { 
            print(error)
            Task { @MainActor in
                showToast.wrappedValue = 4 // Failed to save
                os_log("%{public}s %{public}s", log: .default, "Error moving file: \(String(describing: error))");
            }
        }

    }.resume()

}

func saveFile(post: PostContent, showToast: Binding<Int>) {
    ensurePhotoAuthorization { granted in
        DispatchQueue.main.async {
            if !granted {
                showToast.wrappedValue = 3 // Not authorized
                return
            }
            performSave(post: post, showToast: showToast)
        }
    }
}

private func performSave(post: PostContent, showToast: Binding<Int>) {
    let ext = String(post.file.ext)
    if ["webm", "mp4"].contains(ext) {
        if let videoLink = getVideoLink(post: post) {
            downloadVideoLinkAndCreateAsset(videoLink.absoluteString, showToast: showToast)
        } else {
            showToast.wrappedValue = 1 // Failed to save
        }
        return
    }

    // Images and gifs
    let isGif = ext == "gif"
    guard let urlString = post.file.url, let url = URL(string: urlString) else {
        showToast.wrappedValue = 1 // Failed to save
        return
    }

    DispatchQueue.global().async {
        let data = try? Data(contentsOf: url)
        if isGif, let data = data, UIImage(data: data) != nil {
            writeGifToPhotoAlbum(data: data, showToast: showToast)
            return
        }
        let image = data.flatMap { UIImage(data: $0) }
        DispatchQueue.main.async {
            if let image = image {
                writeToPhotoAlbum(image: image)
                showToast.wrappedValue = 2 // Success
            } else {
                showToast.wrappedValue = 1 // Failed to save
            }
        }
    }
}
