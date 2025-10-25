;; Warranty Transfer Manager Contract
;; Manages construction warranties with automatic transfers between owners

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-warranty (err u103))
(define-constant err-expired (err u104))
(define-constant err-already-exists (err u105))
(define-constant err-invalid-transfer (err u106))
(define-constant err-claim-not-found (err u107))
(define-constant err-insufficient-coverage (err u108))

;; Data Variables
(define-data-var warranty-nonce uint u0)
(define-data-var claim-nonce uint u0)

;; Warranty Types
(define-constant warranty-type-structural u1)
(define-constant warranty-type-systems u2)
(define-constant warranty-type-components u3)
(define-constant warranty-type-appliances u4)
(define-constant warranty-type-workmanship u5)

;; Claim Status
(define-constant status-pending u1)
(define-constant status-approved u2)
(define-constant status-rejected u3)
(define-constant status-completed u4)

;; Data Maps
(define-map warranties
    { warranty-id: uint }
    {
        property-id: (string-ascii 100),
        builder: principal,
        current-owner: principal,
        warranty-type: uint,
        coverage-amount: uint,
        start-block: uint,
        duration-blocks: uint,
        terms-hash: (string-ascii 64),
        active: bool
    }
)

(define-map warranty-claims
    { claim-id: uint }
    {
        warranty-id: uint,
        claimant: principal,
        claim-amount: uint,
        description: (string-ascii 500),
        submitted-block: uint,
        status: uint,
        approved-amount: uint
    }
)

(define-map property-warranties
    { property-id: (string-ascii 100) }
    { warranty-ids: (list 50 uint) }
)

(define-map owner-warranties
    { owner: principal }
    { warranty-ids: (list 100 uint) }
)

(define-map warranty-transfers
    { warranty-id: uint, transfer-id: uint }
    {
        from-owner: principal,
        to-owner: principal,
        transfer-block: uint,
        transfer-hash: (string-ascii 64)
    }
)

(define-map warranty-payouts
    { claim-id: uint }
    {
        payout-amount: uint,
        recipient: principal,
        processed-block: uint,
        transaction-hash: (string-ascii 64)
    }
)

;; Private Functions
(define-private (is-warranty-valid (warranty-id uint))
    (match (map-get? warranties { warranty-id: warranty-id })
        warranty (and 
            (get active warranty)
            (< stacks-block-height (+ (get start-block warranty) (get duration-blocks warranty)))
        )
        false
    )
)

(define-private (is-warranty-owner (warranty-id uint) (caller principal))
    (match (map-get? warranties { warranty-id: warranty-id })
        warranty (is-eq (get current-owner warranty) caller)
        false
    )
)

(define-private (add-to-owner-warranties (owner principal) (warranty-id uint))
    (let (
        (current-warranties (default-to { warranty-ids: (list) } 
            (map-get? owner-warranties { owner: owner })))
    )
        (map-set owner-warranties
            { owner: owner }
            { warranty-ids: (unwrap-panic (as-max-len? 
                (append (get warranty-ids current-warranties) warranty-id) u100)) }
        )
    )
)

;; Public Functions

;; Register a new warranty
(define-public (register-warranty 
    (property-id (string-ascii 100))
    (warranty-type uint)
    (coverage-amount uint)
    (duration-blocks uint)
    (terms-hash (string-ascii 64))
    (owner principal))
    (let (
        (warranty-id (+ (var-get warranty-nonce) u1))
    )
        (asserts! (or (is-eq tx-sender contract-owner) 
                     (is-eq tx-sender owner)) err-unauthorized)
        (asserts! (<= warranty-type warranty-type-workmanship) err-invalid-warranty)
        (asserts! (> coverage-amount u0) err-invalid-warranty)
        (asserts! (> duration-blocks u0) err-invalid-warranty)
        
        (map-set warranties
            { warranty-id: warranty-id }
            {
                property-id: property-id,
                builder: tx-sender,
                current-owner: owner,
                warranty-type: warranty-type,
                coverage-amount: coverage-amount,
                start-block: stacks-block-height,
                duration-blocks: duration-blocks,
                terms-hash: terms-hash,
                active: true
            }
        )
        
        (add-to-owner-warranties owner warranty-id)
        (var-set warranty-nonce warranty-id)
        (ok warranty-id)
    )
)

;; Transfer warranty to new owner
(define-public (transfer-warranty (warranty-id uint) (new-owner principal) (transfer-hash (string-ascii 64)))
    (let (
        (warranty (unwrap! (map-get? warranties { warranty-id: warranty-id }) err-not-found))
        (old-owner (get current-owner warranty))
    )
        (asserts! (is-eq tx-sender old-owner) err-unauthorized)
        (asserts! (get active warranty) err-invalid-warranty)
        (asserts! (is-warranty-valid warranty-id) err-expired)
        (asserts! (not (is-eq old-owner new-owner)) err-invalid-transfer)
        
        (map-set warranties
            { warranty-id: warranty-id }
            (merge warranty { current-owner: new-owner })
        )
        
        (map-set warranty-transfers
            { warranty-id: warranty-id, transfer-id: stacks-block-height }
            {
                from-owner: old-owner,
                to-owner: new-owner,
                transfer-block: stacks-block-height,
                transfer-hash: transfer-hash
            }
        )
        
        (add-to-owner-warranties new-owner warranty-id)
        (ok true)
    )
)

;; Submit a warranty claim
(define-public (submit-claim 
    (warranty-id uint)
    (claim-amount uint)
    (description (string-ascii 500)))
    (let (
        (claim-id (+ (var-get claim-nonce) u1))
        (warranty (unwrap! (map-get? warranties { warranty-id: warranty-id }) err-not-found))
    )
        (asserts! (is-warranty-owner warranty-id tx-sender) err-unauthorized)
        (asserts! (is-warranty-valid warranty-id) err-expired)
        (asserts! (<= claim-amount (get coverage-amount warranty)) err-insufficient-coverage)
        
        (map-set warranty-claims
            { claim-id: claim-id }
            {
                warranty-id: warranty-id,
                claimant: tx-sender,
                claim-amount: claim-amount,
                description: description,
                submitted-block: stacks-block-height,
                status: status-pending,
                approved-amount: u0
            }
        )
        
        (var-set claim-nonce claim-id)
        (ok claim-id)
    )
)

;; Approve or reject claim
(define-public (process-claim (claim-id uint) (approved bool) (approved-amount uint))
    (let (
        (claim (unwrap! (map-get? warranty-claims { claim-id: claim-id }) err-claim-not-found))
        (warranty (unwrap! (map-get? warranties { warranty-id: (get warranty-id claim) }) err-not-found))
    )
        (asserts! (or (is-eq tx-sender contract-owner)
                     (is-eq tx-sender (get builder warranty))) err-unauthorized)
        (asserts! (is-eq (get status claim) status-pending) err-unauthorized)
        
        (if approved
            (begin
                (asserts! (<= approved-amount (get claim-amount claim)) err-insufficient-coverage)
                (map-set warranty-claims
                    { claim-id: claim-id }
                    (merge claim { 
                        status: status-approved,
                        approved-amount: approved-amount
                    })
                )
            )
            (map-set warranty-claims
                { claim-id: claim-id }
                (merge claim { status: status-rejected })
            )
        )
        (ok true)
    )
)

;; Process payout for approved claim
(define-public (process-payout (claim-id uint) (transaction-hash (string-ascii 64)))
    (let (
        (claim (unwrap! (map-get? warranty-claims { claim-id: claim-id }) err-claim-not-found))
        (warranty (unwrap! (map-get? warranties { warranty-id: (get warranty-id claim) }) err-not-found))
    )
        (asserts! (or (is-eq tx-sender contract-owner)
                     (is-eq tx-sender (get builder warranty))) err-unauthorized)
        (asserts! (is-eq (get status claim) status-approved) err-unauthorized)
        
        (map-set warranty-payouts
            { claim-id: claim-id }
            {
                payout-amount: (get approved-amount claim),
                recipient: (get claimant claim),
                processed-block: stacks-block-height,
                transaction-hash: transaction-hash
            }
        )
        
        (map-set warranty-claims
            { claim-id: claim-id }
            (merge claim { status: status-completed })
        )
        
        (ok true)
    )
)

;; Deactivate warranty
(define-public (deactivate-warranty (warranty-id uint))
    (let (
        (warranty (unwrap! (map-get? warranties { warranty-id: warranty-id }) err-not-found))
    )
        (asserts! (or (is-eq tx-sender contract-owner)
                     (is-eq tx-sender (get builder warranty))
                     (is-eq tx-sender (get current-owner warranty))) err-unauthorized)
        
        (map-set warranties
            { warranty-id: warranty-id }
            (merge warranty { active: false })
        )
        (ok true)
    )
)

;; Read-only Functions

;; Get warranty details
(define-read-only (get-warranty (warranty-id uint))
    (map-get? warranties { warranty-id: warranty-id })
)

;; Get claim details
(define-read-only (get-claim (claim-id uint))
    (map-get? warranty-claims { claim-id: claim-id })
)

;; Get payout details
(define-read-only (get-payout (claim-id uint))
    (map-get? warranty-payouts { claim-id: claim-id })
)

;; Verify warranty coverage
(define-read-only (verify-coverage (warranty-id uint))
    (ok {
        is-valid: (is-warranty-valid warranty-id),
        warranty: (map-get? warranties { warranty-id: warranty-id })
    })
)

;; Get owner's warranties
(define-read-only (get-owner-warranties (owner principal))
    (map-get? owner-warranties { owner: owner })
)

;; Get warranty status
(define-read-only (get-warranty-status (warranty-id uint))
    (match (map-get? warranties { warranty-id: warranty-id })
        warranty (ok {
            active: (get active warranty),
            expired: (>= stacks-block-height (+ (get start-block warranty) (get duration-blocks warranty))),
            blocks-remaining: (if (< stacks-block-height (+ (get start-block warranty) (get duration-blocks warranty)))
                (- (+ (get start-block warranty) (get duration-blocks warranty)) stacks-block-height)
                u0
            )
        })
        err-not-found
    )
)

;; Get transfer history
(define-read-only (get-transfer (warranty-id uint) (transfer-id uint))
    (map-get? warranty-transfers { warranty-id: warranty-id, transfer-id: transfer-id })
)

;; title: warranty-transfer-manager
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

