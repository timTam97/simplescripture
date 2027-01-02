//
//  PSBookmarkFolder.swift
//  PocketSword
//
//  The hex/rgb colour string formatting is persisted; keep it byte-identical.
//

import Foundation
import UIKit

@objc(PSBookmarkFolder)
class PSBookmarkFolder: PSBookmarkObject {

    @objc var children: [Any]?

    // MARK: - Colour helpers

    @objc(hexStringFromColor:)
    class func hexString(from color: UIColor) -> String {
        let c = color.cgColor.components ?? [0, 0, 0]
        var r: CGFloat = c.count > 0 ? c[0] : 0
        var g: CGFloat = c.count > 1 ? c[1] : 0
        var b: CGFloat = c.count > 2 ? c[2] : 0

        // Fix range if needed
        if r < 0.0 { r = 0.0 }
        if g < 0.0 { g = 0.0 }
        if b < 0.0 { b = 0.0 }

        if r > 1.0 { r = 1.0 }
        if g > 1.0 { g = 1.0 }
        if b > 1.0 { b = 1.0 }

        // Convert to hex string between 0x00 and 0xFF
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    @objc(colorFromHexString:)
    class func color(fromHexString hexString: String?) -> UIColor {
        guard let hexString = hexString, hexString.count >= 7 else {
            return UIColor.clear
        }
        let ns = hexString as NSString
        let rString = "0x" + ns.substring(with: NSRange(location: 1, length: 2))
        var r: Float = 0, g: Float = 0, b: Float = 0
        Scanner(string: rString).scanHexFloat(&r)
        let gString = "0x" + ns.substring(with: NSRange(location: 3, length: 2))
        Scanner(string: gString).scanHexFloat(&g)
        let bString = "0x" + ns.substring(with: NSRange(location: 5, length: 2))
        Scanner(string: bString).scanHexFloat(&b)

        return UIColor(red: CGFloat(r / 255.0), green: CGFloat(g / 255.0), blue: CGFloat(b / 255.0), alpha: 0.8)
    }

    @objc(rgbStringFromHexString:)
    class func rgbString(fromHexString hexString: String?) -> String {
        guard let hexString = hexString, hexString.count >= 7 else {
            return "transparent"
        }
        let ns = hexString as NSString
        let rString = "0x" + ns.substring(with: NSRange(location: 1, length: 2))
        var r: Float = 0, g: Float = 0, b: Float = 0
        Scanner(string: rString).scanHexFloat(&r)
        let gString = "0x" + ns.substring(with: NSRange(location: 3, length: 2))
        Scanner(string: gString).scanHexFloat(&g)
        let bString = "0x" + ns.substring(with: NSRange(location: 5, length: 2))
        Scanner(string: bString).scanHexFloat(&b)

        return String(format: "rgba(%d,%d,%d,0.8)", Int(r), Int(g), Int(b))
    }

    // MARK: - Init

    @objc override init() {
        super.init()
        setFolderFlag(true)
    }

    @objc init(name n: String?, dateAdded da: Date?, dateLastAccessed dla: Date?, rgbHexString rgb: String?, children c: [Any]?) {
        super.init(name: n, dateAdded: da, dateLastAccessed: dla)
        self.rgbHexString = rgb
        self.children = c
        setFolderFlag(true)
    }

    // MARK: - Children management

    @objc(addChild:)
    func addChild(_ child: PSBookmarkObject) {
        var tmpArray: [Any] = []
        if let children = children {
            tmpArray.append(contentsOf: children)
        }
        tmpArray.append(child)
        self.children = tmpArray
    }

    @objc(addChildren:)
    func addChildren(_ kids: [Any]) {
        var tmpArray: [Any] = []
        if let children = children {
            tmpArray.append(contentsOf: children)
        }
        tmpArray.append(contentsOf: kids)
        self.children = tmpArray
    }

    @objc func folders() -> [Any] {
        var ret: [Any] = []
        for obj in children ?? [] {
            if let bm = obj as? PSBookmarkObject, bm.folder {
                ret.append(bm)
            }
        }
        return ret
    }

    /// The colour of every verse of a chapter that a bookmark in a coloured folder
    /// stands on, keyed by the verse as the bookmark's ref writes it. Where several
    /// stand on one verse, the first in the tree's order has it.
    ///
    /// For the whole chapter at once, because finding them walks every bookmark there
    /// is: asked verse by verse, 200 bookmarks cost Psalms 119 nine milliseconds.
    func highlightRGBColourStrings(forBookAndChapterRef bookAndChapterRef: String) -> [String: String] {
        var colours: [String: String] = [:]
        for case let bookmark as PSBookmark in getBookmarks(forBookAndChapterRef: bookAndChapterRef)
        where bookmark.rgbHexString != nil {
            // The data always carries a "book chap:verse" ref here.
            let verse = (bookmark.ref ?? "").components(separatedBy: ":")[1]
            if colours[verse] == nil {
                colours[verse] = PSBookmarkFolder.rgbString(fromHexString: bookmark.rgbHexString)
            }
        }
        return colours
    }

    @objc(getBookmarksForBookAndChapterRef:)
    func getBookmarks(forBookAndChapterRef bookAndChapterRef: String) -> NSMutableArray {
        let ret = NSMutableArray()
        for case let bookmarkObject as PSBookmarkObject in (children ?? []) {
            if type(of: bookmarkObject) == PSBookmark.self {
                // tis a bookmark
                let bm = bookmarkObject as! PSBookmark
                let refString = (bm.ref ?? "") as NSString
                let colonLocation = refString.range(of: ":")
                if colonLocation.location != NSNotFound {
                    let bookmarkBookAndChapterRef = refString.substring(to: colonLocation.location)
                    if bookmarkBookAndChapterRef == bookAndChapterRef {
                        // tmp set the colour hex string to the colour of the enclosing folder (us/self!).
                        bookmarkObject.rgbHexString = self.rgbHexString
                        ret.add(bookmarkObject)
                    }
                }
            } else if let folder = bookmarkObject as? PSBookmarkFolder {
                // or could either be a PSBookmarkFolder or the PSBookmarks
                ret.addObjects(from: folder.getBookmarks(forBookAndChapterRef: bookAndChapterRef) as [AnyObject])
            }
        }
        return ret
    }
}
