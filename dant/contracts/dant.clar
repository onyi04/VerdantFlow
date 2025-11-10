;; VerdantFlow - Decentralized Capital Allocation Protocol

;; Define SIP-010 Fungible Token Trait
(define-trait ft-trait
    (
        (transfer (uint principal principal (optional (buff 34))) (response bool uint))
        (get-name () (response (string-ascii 32) uint))
        (get-symbol () (response (string-ascii 32) uint))
        (get-decimals () (response uint uint))
        (get-balance (principal) (response uint uint))
        (get-total-supply () (response uint uint))
        (get-token-uri () (response (optional (string-utf8 256)) uint))
    )
)

;; Constants
(define-constant protocol-authority tx-sender)
(define-constant err-authority-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-state (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-invalid-amount (err u105))
(define-constant err-invalid-token (err u106))
(define-constant err-invalid-checkpoint (err u107))
(define-constant err-insufficient-consensus (err u108))
(define-constant err-no-consensus (err u109))

;; Data Maps
(define-map capital-reservoirs
    { reservoir-id: uint }
    {
        authority: principal,
        total-allocation: uint,
        available-allocation: uint,
        token-contract: principal,
        operational: bool
    }
)

(define-map initiatives
    { initiative-id: uint }
    {
        proposer: principal,
        reservoir-id: uint,
        requested-allocation: uint,
        state: (string-ascii 20),  ;; pending, sanctioned, declined, fulfilled
        checkpoints: (list 5 {
            specification: (string-ascii 100),
            allocation: uint,
            achieved: bool
        })
    }
)

(define-map consensus-signals
    { initiative-id: uint, signaler: principal }
    { endorsement: bool }
)

;; Consensus tracking
(define-map consensus-metrics
    { initiative-id: uint }
    {
        endorsement-count: uint,
        signal-count: uint
    }
)

;; Data Variables
(define-data-var active-reservoir-id uint u0)
(define-data-var active-initiative-id uint u0)
(define-data-var threshold-allocation-floor uint u1000000)
(define-data-var threshold-allocation-ceiling uint u1000000000)
(define-data-var threshold-signals-required uint u3)
(define-data-var threshold-consensus-ratio uint u50)

;; Private Functions
(define-private (validate-reservoir-id (reservoir-id uint))
    (<= reservoir-id (var-get active-reservoir-id))
)

(define-private (validate-initiative-id (initiative-id uint))
    (<= initiative-id (var-get active-initiative-id))
)

(define-private (validate-allocation (allocation uint))
    (and 
        (>= allocation (var-get threshold-allocation-floor))
        (<= allocation (var-get threshold-allocation-ceiling))
    )
)

(define-private (validate-checkpoints (checkpoints (list 5 {
    specification: (string-ascii 100),
    allocation: uint,
    achieved: bool
})))
    (let
        (
            (aggregate-checkpoint-allocation (fold + (map extract-checkpoint-allocation checkpoints) u0))
        )
        (> (len checkpoints) u0)
    )
)

(define-private (extract-checkpoint-allocation (checkpoint {
    specification: (string-ascii 100),
    allocation: uint,
    achieved: bool
}))
    (get allocation checkpoint)
)

;; Public Functions

;; Create Capital Reservoir
(define-public (establish-capital-reservoir (total-allocation uint) (token-contract <ft-trait>))
    (let
        (
            (reservoir-id (+ (var-get active-reservoir-id) u1))
            (token-principal (contract-of token-contract))
        )
        ;; Check permissions
        (asserts! (is-eq tx-sender protocol-authority) err-authority-only)
        ;; Validate allocation
        (asserts! (validate-allocation total-allocation) err-invalid-amount)
        ;; Check token balance
        (asserts! 
            (is-ok (contract-call? token-contract get-balance tx-sender)) 
            err-invalid-token
        )
        
        (map-set capital-reservoirs
            { reservoir-id: reservoir-id }
            {
                authority: tx-sender,
                total-allocation: total-allocation,
                available-allocation: total-allocation,
                token-contract: token-principal,
                operational: true
            }
        )
        (var-set active-reservoir-id reservoir-id)
        (ok reservoir-id)
    )
)

;; Submit Initiative
(define-public (submit-initiative 
    (reservoir-id uint)
    (requested-allocation uint)
    (checkpoints (list 5 {
        specification: (string-ascii 100),
        allocation: uint,
        achieved: bool
    })))
    (let
        (
            (initiative-id (+ (var-get active-initiative-id) u1))
            (reservoir (unwrap! (map-get? capital-reservoirs { reservoir-id: reservoir-id }) err-not-found))
        )
        ;; Validate reservoir id and state
        (asserts! (validate-reservoir-id reservoir-id) err-not-found)
        (asserts! (get operational reservoir) err-invalid-state)
        ;; Validate requested allocation
        (asserts! (validate-allocation requested-allocation) err-invalid-amount)
        (asserts! (<= requested-allocation (get available-allocation reservoir)) err-insufficient-funds)
        ;; Validate checkpoints
        (asserts! (validate-checkpoints checkpoints) err-invalid-checkpoint)
        
        (map-set initiatives
            { initiative-id: initiative-id }
            {
                proposer: tx-sender,
                reservoir-id: reservoir-id,
                requested-allocation: requested-allocation,
                state: "pending",
                checkpoints: checkpoints
            }
        )
        (var-set active-initiative-id initiative-id)
        (ok initiative-id)
    )
)

;; Get consensus metrics for an initiative
(define-read-only (retrieve-consensus-metrics (initiative-id uint))
    (ok (default-to 
        { endorsement-count: u0, signal-count: u0 }
        (map-get? consensus-metrics { initiative-id: initiative-id })
    ))
)

;; Signal Consensus on Initiative
(define-public (signal-consensus (initiative-id uint) (endorsement bool))
    (let
        (
            ;; First validate the initiative-id
            (valid-id (asserts! (validate-initiative-id initiative-id) err-not-found))
            (initiative (unwrap! (map-get? initiatives { initiative-id: initiative-id }) err-not-found))
            (current-metrics (default-to 
                { endorsement-count: u0, signal-count: u0 }
                (map-get? consensus-metrics { initiative-id: initiative-id })))
        )
        ;; Validate initiative state
        (asserts! (is-eq (get state initiative) "pending") err-invalid-state)
        ;; Check if signaler has already signaled
        (asserts! (is-none (map-get? consensus-signals { initiative-id: initiative-id, signaler: tx-sender })) err-invalid-state)
        
        ;; Record the signal
        (map-set consensus-signals
            { initiative-id: initiative-id, signaler: tx-sender }
            { endorsement: endorsement }
        )

        ;; Update consensus metrics
        (map-set consensus-metrics
            { initiative-id: initiative-id }
            {
                endorsement-count: (if endorsement 
                    (+ (get endorsement-count current-metrics) u1)
                    (get endorsement-count current-metrics)),
                signal-count: (+ (get signal-count current-metrics) u1)
            }
        )
        (ok true)
    )
)

;; Achieve Checkpoint
(define-public (achieve-checkpoint (initiative-id uint) (checkpoint-index uint))
    (let
        (
            ;; First validate the initiative-id
            (valid-id (asserts! (validate-initiative-id initiative-id) err-not-found))
            (initiative (unwrap! (map-get? initiatives { initiative-id: initiative-id }) err-not-found))
            (reservoir (unwrap! (map-get? capital-reservoirs { reservoir-id: (get reservoir-id initiative) }) err-not-found))
        )
        ;; Validate initiative state
        (asserts! (is-eq (get state initiative) "sanctioned") err-invalid-state)
        ;; Validate user is the proposer
        (asserts! (is-eq tx-sender (get proposer initiative)) err-unauthorized)
        ;; Validate checkpoint index
        (asserts! (< checkpoint-index (len (get checkpoints initiative))) err-invalid-checkpoint)
        
        (ok true)
    )
)

;; Ratify or Decline Initiative
(define-public (ratify-initiative (initiative-id uint))
    (let
        (
            ;; First validate the initiative-id
            (valid-id (asserts! (validate-initiative-id initiative-id) err-not-found))
            (initiative (unwrap! (map-get? initiatives { initiative-id: initiative-id }) err-not-found))
            (reservoir (unwrap! (map-get? capital-reservoirs { reservoir-id: (get reservoir-id initiative) }) err-not-found))
            (consensus-tally (default-to 
                { endorsement-count: u0, signal-count: u0 }
                (map-get? consensus-metrics { initiative-id: initiative-id })))
        )
        ;; Check permissions
        (asserts! (is-eq tx-sender (get authority reservoir)) err-authority-only)
        ;; Check initiative is pending
        (asserts! (is-eq (get state initiative) "pending") err-invalid-state)
        ;; Check minimum signals
        (asserts! (>= (get signal-count consensus-tally) (var-get threshold-signals-required)) err-insufficient-consensus)
        ;; Check if there are any signals
        (asserts! (> (get signal-count consensus-tally) u0) err-no-consensus)
        
        ;; Calculate if initiative is sanctioned (more than threshold consensus ratio)
        (if (>= (get endorsement-count consensus-tally) 
            (/ (* (get signal-count consensus-tally) (var-get threshold-consensus-ratio)) u100))
            ;; Sanction initiative
            (begin
                (map-set initiatives
                    { initiative-id: initiative-id }
                    (merge initiative { state: "sanctioned" })
                )
                ;; Update reservoir available allocation
                (map-set capital-reservoirs
                    { reservoir-id: (get reservoir-id initiative) }
                    (merge reservoir 
                        { available-allocation: (- (get available-allocation reservoir) (get requested-allocation initiative)) }
                    )
                )
                (ok true)
            )
            ;; Decline initiative
            (begin
                (map-set initiatives
                    { initiative-id: initiative-id }
                    (merge initiative { state: "declined" })
                )
                (ok true)
            )
        )
    )
)