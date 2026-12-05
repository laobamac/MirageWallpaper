//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import CommonCrypto
import CryptoKit
import Foundation

/// RFC 9382 `SPAKE2-P256-SHA256-HKDF-HMAC` password-authenticated key exchange.
/// Uses constant-time 256-bit Montgomery field arithmetic and complete projective P-256 addition
/// (Renes-Costello-Batina 2015, Algorithm 4) with no external dependencies.
enum MirageSyncSPAKE2 {
    private static let pbkdf2Iterations: UInt32 = 100_000
    private static let passwordSalt = Data("MirageSync-v1-spake2-p256-w".utf8)
    static let clientRoleID = Data("MirageSync-v1-client".utf8)
    static let serverRoleID = Data("MirageSync-v1-server".utf8)

    struct SPAKE2Keys: Sendable, Equatable {
        let ke: Data
        let ka: Data
        let kcA: Data
        let kcB: Data
        let cA: Data
        let cB: Data
    }

    struct Scalar: Sendable, Equatable {
        fileprivate var v: U256

        var isZero: Bool {
            v.isZero
        }

        var bigEndianData: Data {
            v.bigEndianData
        }

        static func fromBigEndian32(_ data: Data) -> Scalar? {
            guard data.count == 32 else { return nil }
            let raw = U256(bigEndian32: data)
            guard raw < P256Constants.n else { return nil }
            return Scalar(v: raw)
        }
    }

    // MARK: - Public SPAKE2 Operations

    static func derivePasswordScalar(pin: String) throws -> Scalar {
        guard !pin.isEmpty else {
            throw MirageSyncError.authRejected(
                status: MirageSyncProtocol.AuthStatus.failed.rawValue,
                message: L("配对密钥不能为空")
            )
        }
        let utf8 = ContiguousArray(pin.utf8)
        var derived = [UInt8](repeating: 0, count: 48)
        let status: CCCryptorStatus = utf8.withUnsafeBytes { passRaw in
            let passPtr = passRaw.baseAddress?.assumingMemoryBound(to: CChar.self)
            return passwordSalt.withUnsafeBytes { saltRaw in
                let saltPtr = saltRaw.bindMemory(to: UInt8.self).baseAddress
                return CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passPtr,
                    utf8.count,
                    saltPtr,
                    passwordSalt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    pbkdf2Iterations,
                    &derived,
                    derived.count
                )
            }
        }
        guard status == kCCSuccess else {
            throw MirageSyncError.protocolError("PBKDF2 SPAKE2 key derivation failed: \(status)")
        }
        let scalar = reduceScalarModN(Data(derived))
        guard !scalar.isZero else {
            throw MirageSyncError.protocolError("Derived zero SPAKE2 password scalar")
        }
        return scalar
    }

    static func reduceScalarModN(_ bytes: Data) -> Scalar {
        var acc = U256.zero
        for byte in bytes {
            for shift in (0..<8).reversed() {
                let bit = UInt64((byte >> shift) & 1)
                let shifted0 = (acc.l0 << 1) | bit
                let shifted1 = (acc.l1 << 1) | (acc.l0 >> 63)
                let shifted2 = (acc.l2 << 1) | (acc.l1 >> 63)
                let shifted3 = (acc.l3 << 1) | (acc.l2 >> 63)
                let carry = acc.l3 >> 63
                let doubled = U256(shifted0, shifted1, shifted2, shifted3)
                let (diff, borrow) = doubled.subBorrow(P256Constants.n)
                let needSub = (carry | (borrow ^ 1)) & 1
                acc = U256.select(doubled, diff, condition: needSub)
            }
        }
        return Scalar(v: acc)
    }

    static func randomNonZeroScalar() -> Scalar {
        while true {
            let candidate = reduceScalarModN(MirageSyncCrypto.randomBytes(48))
            if !candidate.isZero {
                return candidate
            }
        }
    }

    static func makeClientShare(x: Scalar, w: Scalar) -> Data {
        let xG = scalarMul(x, P256Constants.gProj)
        let wM = scalarMul(w, P256Constants.mProj)
        let pA = addComplete(xG, wM)
        return encodeAffineUncompressed(pA) ?? Data(repeating: 0, count: 65)
    }

    static func makeServerShare(y: Scalar, w: Scalar) -> Data {
        let yG = scalarMul(y, P256Constants.gProj)
        let wN = scalarMul(w, P256Constants.nProj)
        let pB = addComplete(yG, wN)
        return encodeAffineUncompressed(pB) ?? Data(repeating: 0, count: 65)
    }

    static func computeClientSharedPoint(x: Scalar, w: Scalar, peerShareB: Data) throws -> Data {
        let pB = try decodeAffinePoint(peerShareB)
        let wN = scalarMul(w, P256Constants.nProj)
        let unblinded = addComplete(pB, negate(wN))
        let kProj = scalarMul(x, unblinded)
        guard let encoded = encodeAffineUncompressed(kProj) else {
            throw MirageSyncError.protocolError("Invalid SPAKE2 shared element")
        }
        return encoded
    }

    struct ServerSharedPointResult: Sendable {
        let sharedK: Data
        let isInvalidShare: Bool
    }

    /// Validates `peerShareA` and computes `K = y * (pA - w * M)`.
    /// Returns `nil` when `pA == w * M` (or `K` is infinity) after executing identical
    /// constant-time field inversion and affine encoding.
    static func computeServerSharedPoint(y: Scalar, w: Scalar, peerShareA: Data) throws -> Data? {
        let pA = try decodeAffinePoint(peerShareA)
        let wM = scalarMul(w, P256Constants.mProj)
        let unblinded = addComplete(pA, negate(wM))
        let kProj = scalarMul(y, unblinded)
        let (encoded, isInf) = encodeAffineUncompressedConstantTime(kProj)
        return isInf == 0 ? encoded : nil
    }

    /// Validates `peerShareA` and computes `K = y * (pA - w * M)` without branching on the
    /// point-at-infinity condition (`pA == w * M`). Always executes field inversion, affine
    /// encoding, and branchless byte selection against `fallbackRandomK`.
    static func computeServerSharedPointConstantTime(
        y: Scalar,
        w: Scalar,
        peerShareA: Data,
        fallbackRandomK: Data
    ) throws -> ServerSharedPointResult {
        guard fallbackRandomK.count == 65 else {
            throw MirageSyncError.protocolError("Invalid SPAKE2 fallback element length")
        }
        let pA = try decodeAffinePoint(peerShareA)
        let wM = scalarMul(w, P256Constants.mProj)
        let unblinded = addComplete(pA, negate(wM))
        let kProj = scalarMul(y, unblinded)
        let (encodedK, isInf) = encodeAffineUncompressedConstantTime(kProj)
        let mask = UInt8(truncatingIfNeeded: UInt64(0) &- (isInf & 1))
        var selected = [UInt8](repeating: 0, count: 65)
        encodedK.withUnsafeBytes { encBytes in
            fallbackRandomK.withUnsafeBytes { fbBytes in
                for idx in 0..<65 {
                    let a = encBytes[idx]
                    let b = fbBytes[idx]
                    selected[idx] = a ^ (mask & (a ^ b))
                }
            }
        }
        return ServerSharedPointResult(sharedK: Data(selected), isInvalidShare: isInf != 0)
    }

    static func deriveTranscriptAndKeys(
        clientID: Data = clientRoleID,
        serverID: Data = serverRoleID,
        pA: Data,
        pB: Data,
        sharedK: Data,
        wBytes: Data,
        aad: Data = Data()
    ) -> SPAKE2Keys {
        var tt = Data()
        tt.reserveCapacity(48 + clientID.count + serverID.count + pA.count + pB.count + sharedK.count + wBytes.count)
        appendLengthPrefixed(clientID, to: &tt)
        appendLengthPrefixed(serverID, to: &tt)
        appendLengthPrefixed(pA, to: &tt)
        appendLengthPrefixed(pB, to: &tt)
        appendLengthPrefixed(sharedK, to: &tt)
        appendLengthPrefixed(wBytes, to: &tt)

        let digest = Data(SHA256.hash(data: tt))
        let ke = Data(digest.prefix(16))
        let ka = Data(digest.dropFirst(16))

        var info = Data("ConfirmationKeys".utf8)
        info.append(aad)
        let okm = MirageSyncCrypto.hkdfSHA256(ikm: ka, salt: Data(), info: info, length: 64)
        let kcA = Data(okm.prefix(32))
        let kcB = Data(okm.dropFirst(32))

        let cA = Data(HMAC<SHA256>.authenticationCode(for: tt, using: SymmetricKey(data: kcA)))
        let cB = Data(HMAC<SHA256>.authenticationCode(for: tt, using: SymmetricKey(data: kcB)))
        return SPAKE2Keys(ke: ke, ka: ka, kcA: kcA, kcB: kcB, cA: cA, cB: cB)
    }

    // MARK: - Internal Helpers Exposed for Self-Tests

    static func scalarMulGenerator(_ scalar: Scalar) -> Data? {
        encodeAffineUncompressed(scalarMul(scalar, P256Constants.gProj))
    }

    static func scalarMulPoint(_ scalar: Scalar, pointX963: Data) throws -> Data? {
        let proj = try decodeAffinePoint(pointX963)
        return encodeAffineUncompressed(scalarMul(scalar, proj))
    }

    // MARK: - Point Encoding & Curve Arithmetic

    private static func appendLengthPrefixed(_ bytes: Data, to output: inout Data) {
        var len = UInt64(bytes.count).littleEndian
        withUnsafeBytes(of: &len) { output.append(contentsOf: $0) }
        output.append(bytes)
    }

    private static func decodeAffinePoint(_ x963: Data) throws -> ProjectivePoint {
        guard x963.count == 65, x963.first == 0x04 else {
            throw MirageSyncError.protocolError("Invalid X9.63 P-256 point")
        }
        let xRaw = U256(bigEndian32: Data(x963[1..<33]))
        let yRaw = U256(bigEndian32: Data(x963[33..<65]))
        guard xRaw < P256Constants.p, yRaw < P256Constants.p else {
            throw MirageSyncError.protocolError("P-256 coordinate out of field bounds")
        }
        let xMont = toMont(xRaw)
        let yMont = toMont(yRaw)
        let y2 = montSqr(yMont)
        let x2 = montSqr(xMont)
        let x3 = montMul(x2, xMont)
        let threeX = fpAdd(fpAdd(xMont, xMont), xMont)
        let rhs = fpAdd(fpSub(x3, threeX), P256Constants.bMont)
        guard y2 == rhs else {
            throw MirageSyncError.protocolError("Point is not on P-256 curve")
        }
        return ProjectivePoint(x: xMont, y: yMont, z: P256Constants.oneMont)
    }

    private static func encodeAffineUncompressed(_ pt: ProjectivePoint) -> Data? {
        let (encoded, isInf) = encodeAffineUncompressedConstantTime(pt)
        return isInf == 0 ? encoded : nil
    }

    private static func encodeAffineUncompressedConstantTime(_ pt: ProjectivePoint) -> (encoded: Data, isInfinity: UInt64) {
        let isInf = pt.z.isZeroBit
        let safeZ = U256.select(pt.z, P256Constants.oneMont, condition: isInf)
        let zInv = fpInv(safeZ)
        let xAff = fromMont(montMul(pt.x, zInv))
        let yAff = fromMont(montMul(pt.y, zInv))
        var out = Data(capacity: 65)
        out.append(0x04)
        out.append(xAff.bigEndianData)
        out.append(yAff.bigEndianData)
        return (out, isInf)
    }

    private static func negate(_ pt: ProjectivePoint) -> ProjectivePoint {
        ProjectivePoint(x: pt.x, y: fpNeg(pt.y), z: pt.z)
    }

    private static func scalarMul(_ scalar: Scalar, _ point: ProjectivePoint) -> ProjectivePoint {
        var r0 = ProjectivePoint.infinity
        var r1 = point
        for bitIdx in (0..<256).reversed() {
            let bit = scalar.v.bit(at: bitIdx)
            ProjectivePoint.condSwap(&r0, &r1, condition: bit)
            r1 = addComplete(r0, r1)
            r0 = addComplete(r0, r0)
            ProjectivePoint.condSwap(&r0, &r1, condition: bit)
        }
        return r0
    }

    /// Complete projective point addition for `E: y^2 = x^3 - 3x + b` (Bosma-Lenstra / RCB).
    /// Handles `P == O`, `Q == O`, `P == Q`, and `P == -Q` identically without branching.
    private static func addComplete(_ p: ProjectivePoint, _ q: ProjectivePoint) -> ProjectivePoint {
        let x1 = p.x, y1 = p.y, z1 = p.z
        let x2 = q.x, y2 = q.y, z2 = q.z

        let t0 = montMul(x1, x2)
        let t1 = montMul(y1, y2)
        let t2 = montMul(z1, z2)

        let t3 = fpSub(montMul(fpAdd(x1, y1), fpAdd(x2, y2)), fpAdd(t0, t1)) // X1*Y2 + X2*Y1
        let t4 = fpSub(montMul(fpAdd(y1, z1), fpAdd(y2, z2)), fpAdd(t1, t2)) // Y1*Z2 + Y2*Z1
        let xz = fpSub(montMul(fpAdd(x1, z1), fpAdd(x2, z2)), fpAdd(t0, t2)) // X1*Z2 + X2*Z1

        let xz3 = fpAdd(fpAdd(xz, xz), xz)
        let b3t2 = montMul(P256Constants.b3Mont, t2)
        let u = fpSub(xz3, b3t2)
        let aTerm = fpAdd(t1, u)
        let bTerm = fpSub(t1, u)

        let t2_3 = fpAdd(fpAdd(t2, t2), t2)
        let t0Plus3t2 = fpAdd(t0, t2_3)
        let threeTerm = fpAdd(fpAdd(t0Plus3t2, t0Plus3t2), t0Plus3t2)
        let cTerm = fpSub(montMul(P256Constants.b3Mont, xz), threeTerm)

        let t0SubT2 = fpSub(t0, t2)
        let dTerm = fpAdd(fpAdd(t0SubT2, t0SubT2), t0SubT2)

        let x3 = fpSub(montMul(t3, aTerm), montMul(t4, cTerm))
        let y3 = fpAdd(montMul(dTerm, cTerm), montMul(aTerm, bTerm))
        let z3 = fpAdd(montMul(t4, bTerm), montMul(t3, dTerm))
        return ProjectivePoint(x: x3, y: y3, z: z3)
    }

    // MARK: - Field Arithmetic (mod p, Montgomery Domain)

    private static func fpAdd(_ a: U256, _ b: U256) -> U256 {
        let (sum, carry) = a.addCarry(b)
        let (diff, borrow) = sum.subBorrow(P256Constants.p)
        let needSub = (carry | (borrow ^ 1)) & 1
        return U256.select(sum, diff, condition: needSub)
    }

    private static func fpSub(_ a: U256, _ b: U256) -> U256 {
        let (diff, borrow) = a.subBorrow(b)
        let (restored, _) = diff.addCarry(P256Constants.p)
        return U256.select(diff, restored, condition: borrow)
    }

    private static func fpNeg(_ a: U256) -> U256 {
        fpSub(.zero, a)
    }

    private static func toMont(_ a: U256) -> U256 {
        montMul(a, P256Constants.r2)
    }

    private static func fromMont(_ a: U256) -> U256 {
        montMul(a, U256(1, 0, 0, 0))
    }

    private static func montSqr(_ a: U256) -> U256 {
        montMul(a, a)
    }

    private static func fpInv(_ a: U256) -> U256 {
        var result = P256Constants.oneMont
        let exp = P256Constants.pMinus2
        for bitIdx in (0..<256).reversed() {
            result = montSqr(result)
            if exp.bit(at: bitIdx) == 1 {
                result = montMul(result, a)
            }
        }
        return result
    }

    /// CIOS Montgomery multiplication modulo P-256 prime (`-p0^-1 mod 2^64 == 1`).
    private static func montMul(_ a: U256, _ b: U256) -> U256 {
        var t0: UInt64 = 0
        var t1: UInt64 = 0
        var t2: UInt64 = 0
        var t3: UInt64 = 0
        var t4: UInt64 = 0

        @inline(__always)
        func step(bi: UInt64) {
            var c: UInt64 = 0
            (c, t0) = mulAdd2(a.l0, bi, t0, c)
            (c, t1) = mulAdd2(a.l1, bi, t1, c)
            (c, t2) = mulAdd2(a.l2, bi, t2, c)
            (c, t3) = mulAdd2(a.l3, bi, t3, c)
            let s4 = t4 &+ c
            let t5 = ((t4 & c) | ((t4 | c) & ~s4)) >> 63
            t4 = s4

            let m = t0 // -p0^-1 mod 2^64 == 1
            let (p0Hi, p0Lo) = mulAdd2(m, P256Constants.p.l0, t0, 0)
            _ = p0Lo
            c = p0Hi
            (c, t0) = mulAdd2(m, P256Constants.p.l1, t1, c)
            (c, t1) = mulAdd2(m, P256Constants.p.l2, t2, c)
            (c, t2) = mulAdd2(m, P256Constants.p.l3, t3, c)
            let f3 = t4 &+ c
            let c3 = ((t4 & c) | ((t4 | c) & ~f3)) >> 63
            t3 = f3
            t4 = t5 &+ c3
        }

        step(bi: b.l0)
        step(bi: b.l1)
        step(bi: b.l2)
        step(bi: b.l3)

        let raw = U256(t0, t1, t2, t3)
        let (diff, borrow) = raw.subBorrow(P256Constants.p)
        let needSub = (t4 | (borrow ^ 1)) & 1
        return U256.select(raw, diff, condition: needSub)
    }

    @inline(__always)
    private static func mulAdd2(_ x: UInt64, _ y: UInt64, _ add1: UInt64, _ add2: UInt64) -> (hi: UInt64, lo: UInt64) {
        let prod = x.multipliedFullWidth(by: y)
        let s1 = prod.low &+ add1
        let c1 = ((prod.low & add1) | ((prod.low | add1) & ~s1)) >> 63
        let s2 = s1 &+ add2
        let c2 = ((s1 & add2) | ((s1 | add2) & ~s2)) >> 63
        let hi = prod.high &+ c1 &+ c2
        return (hi, s2)
    }

    // MARK: - 256-Bit Primitives & Constants

    private struct ProjectivePoint: Sendable {
        var x: U256
        var y: U256
        var z: U256

        static let infinity = ProjectivePoint(
            x: .zero,
            y: P256Constants.oneMont,
            z: .zero
        )

        static func condSwap(_ a: inout ProjectivePoint, _ b: inout ProjectivePoint, condition: UInt64) {
            U256.condSwap(&a.x, &b.x, condition: condition)
            U256.condSwap(&a.y, &b.y, condition: condition)
            U256.condSwap(&a.z, &b.z, condition: condition)
        }
    }

    fileprivate struct U256: Sendable, Equatable, Comparable {
        var l0: UInt64
        var l1: UInt64
        var l2: UInt64
        var l3: UInt64

        static let zero = U256(0, 0, 0, 0)

        init(_ l0: UInt64, _ l1: UInt64, _ l2: UInt64, _ l3: UInt64) {
            self.l0 = l0
            self.l1 = l1
            self.l2 = l2
            self.l3 = l3
        }

        init(bigEndian32 data: Data) {
            self.l3 = Self.loadBE64(data, offset: 0)
            self.l2 = Self.loadBE64(data, offset: 8)
            self.l1 = Self.loadBE64(data, offset: 16)
            self.l0 = Self.loadBE64(data, offset: 24)
        }

        var isZero: Bool {
            (l0 | l1 | l2 | l3) == 0
        }

        var isZeroBit: UInt64 {
            let any = l0 | l1 | l2 | l3
            let nonZero = (any | (0 &- any)) >> 63
            return nonZero ^ 1
        }

        var bigEndianData: Data {
            var data = Data(capacity: 32)
            appendBE64(l3, to: &data)
            appendBE64(l2, to: &data)
            appendBE64(l1, to: &data)
            appendBE64(l0, to: &data)
            return data
        }

        func bit(at index: Int) -> UInt64 {
            switch index >> 6 {
            case 0: return (l0 >> (index & 63)) & 1
            case 1: return (l1 >> (index & 63)) & 1
            case 2: return (l2 >> (index & 63)) & 1
            default: return (l3 >> (index & 63)) & 1
            }
        }

        @inline(__always)
        private static func adc(_ a: UInt64, _ b: UInt64, _ carryIn: UInt64) -> (UInt64, UInt64) {
            let s1 = a &+ b
            let c1 = ((a & b) | ((a | b) & ~s1)) >> 63
            let s2 = s1 &+ carryIn
            let c2 = (s1 & ~s2) >> 63
            return (s2, c1 | c2)
        }

        @inline(__always)
        private static func sbb(_ a: UInt64, _ b: UInt64, _ borrowIn: UInt64) -> (UInt64, UInt64) {
            let d1 = a &- b
            let b1 = ((~a & b) | (~(a ^ b) & d1)) >> 63
            let d2 = d1 &- borrowIn
            let b2 = (~d1 & d2) >> 63
            return (d2, b1 | b2)
        }

        func addCarry(_ other: U256) -> (U256, UInt64) {
            let (s0, c0) = Self.adc(l0, other.l0, 0)
            let (s1, c1) = Self.adc(l1, other.l1, c0)
            let (s2, c2) = Self.adc(l2, other.l2, c1)
            let (s3, c3) = Self.adc(l3, other.l3, c2)
            return (U256(s0, s1, s2, s3), c3)
        }

        func subBorrow(_ other: U256) -> (U256, UInt64) {
            let (d0, b0) = Self.sbb(l0, other.l0, 0)
            let (d1, b1) = Self.sbb(l1, other.l1, b0)
            let (d2, b2) = Self.sbb(l2, other.l2, b1)
            let (d3, b3) = Self.sbb(l3, other.l3, b2)
            return (U256(d0, d1, d2, d3), b3)
        }

        static func < (lhs: U256, rhs: U256) -> Bool {
            let (_, borrow) = lhs.subBorrow(rhs)
            return borrow == 1
        }

        static func == (lhs: U256, rhs: U256) -> Bool {
            ((lhs.l0 ^ rhs.l0) | (lhs.l1 ^ rhs.l1) | (lhs.l2 ^ rhs.l2) | (lhs.l3 ^ rhs.l3)) == 0
        }

        static func select(_ ifZero: U256, _ ifOne: U256, condition: UInt64) -> U256 {
            let mask = UInt64(0) &- (condition & 1)
            return U256(
                ifZero.l0 ^ (mask & (ifZero.l0 ^ ifOne.l0)),
                ifZero.l1 ^ (mask & (ifZero.l1 ^ ifOne.l1)),
                ifZero.l2 ^ (mask & (ifZero.l2 ^ ifOne.l2)),
                ifZero.l3 ^ (mask & (ifZero.l3 ^ ifOne.l3))
            )
        }

        static func condSwap(_ a: inout U256, _ b: inout U256, condition: UInt64) {
            let mask = UInt64(0) &- (condition & 1)
            let d0 = mask & (a.l0 ^ b.l0); a.l0 ^= d0; b.l0 ^= d0
            let d1 = mask & (a.l1 ^ b.l1); a.l1 ^= d1; b.l1 ^= d1
            let d2 = mask & (a.l2 ^ b.l2); a.l2 ^= d2; b.l2 ^= d2
            let d3 = mask & (a.l3 ^ b.l3); a.l3 ^= d3; b.l3 ^= d3
        }

        private static func loadBE64(_ data: Data, offset: Int) -> UInt64 {
            let start = data.startIndex + offset
            var value: UInt64 = 0
            for idx in 0..<8 {
                value = (value << 8) | UInt64(data[start + idx])
            }
            return value
        }

        private func appendBE64(_ word: UInt64, to data: inout Data) {
            var be = word.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
    }

    private enum P256Constants {
        static let p = U256(0xFFFFFFFFFFFFFFFF, 0x00000000FFFFFFFF, 0x0000000000000000, 0xFFFFFFFF00000001)
        static let pMinus2 = U256(0xFFFFFFFFFFFFFFFD, 0x00000000FFFFFFFF, 0x0000000000000000, 0xFFFFFFFF00000001)
        static let n = U256(0xF3B9CAC2FC632551, 0xBCE6FAADA7179E84, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF00000000)

        static let oneMont = U256(0x0000000000000001, 0xFFFFFFFF00000000, 0xFFFFFFFFFFFFFFFF, 0x00000000FFFFFFFE)
        static let r2 = U256(0x0000000000000003, 0xFFFFFFFBFFFFFFFF, 0xFFFFFFFFFFFFFFFE, 0x00000004FFFFFFFD)
        static let bMont = U256(0xD89CDF6229C4BDDF, 0xACF005CD78843090, 0xE5A220ABF7212ED6, 0xDC30061D04874834)
        static let b3Mont = U256(0x89D69E267D4E399F, 0x06D01166698C91B2, 0xB0E66203E5638C84, 0x949012590D95D89C)

        // Generator G (Montgomery affine)
        static let gProj = ProjectivePoint(
            x: montMul(U256(0xF4A13945D898C296, 0x77037D812DEB33A0, 0xF8BCE6E563A440F2, 0x6B17D1F2E12C4247), r2),
            y: montMul(U256(0xCBB6406837BF51F5, 0x2BCE33576B315ECE, 0x8EE7EB4A7C0F9E16, 0x4FE342E2FE1A7F9B), r2),
            z: oneMont
        )

        // RFC 9382 Section 4 / Appendix B P-256 M (compressed 02886e2f97ace46e...)
        static let mProj = ProjectivePoint(
            x: montMul(U256(0xAFD497333D8FA12F, 0x3B64E16EF3DCAB95, 0xBA9DD7242579F299, 0x886E2F97ACE46E55), r2),
            y: montMul(U256(0xCA547D55A12E2D20, 0x5C7BE09419C785E0, 0x4E0B0E65FF02AC8E, 0x5FF355163E43CE22), r2),
            z: oneMont
        )

        // RFC 9382 Section 4 / Appendix B P-256 N (compressed 03d8bbd6c639c629...)
        static let nProj = ProjectivePoint(
            x: montMul(U256(0x4B4F98BAA1292B49, 0x19C629D7014D49A2, 0xB04D997F38C37707, 0xD8BBD6C639C62937), r2),
            y: montMul(U256(0x64490B1E656EDBE7, 0x4D9BD36034808CD5, 0x08A636337F5168C6, 0x07D60AA6BFADE450), r2),
            z: oneMont
        )
    }
}
