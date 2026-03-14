;; Agricultural Data Exchange Smart Contract
;; Enables farmers to monetize verified crop yield data for researchers

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-verified (err u103))
(define-constant err-not-verified (err u104))
(define-constant err-insufficient-balance (err u105))
(define-constant err-already-claimed (err u106))
(define-constant err-invalid-data (err u107))
(define-constant err-already-purchased (err u108))
(define-constant err-invalid-validator (err u109))
(define-constant err-invalid-price (err u110))
(define-constant err-self-verification (err u111))
(define-constant err-reputation-too-low (err u112))

;; Data Variables
(define-data-var dataset-id-nonce uint u0)
(define-data-var verification-id-nonce uint u0)
(define-data-var base-reward uint u1000000)
(define-data-var validator-fee-percentage uint u15)
(define-data-var platform-fee-percentage uint u5)
(define-data-var min-validator-stake uint u500000)
(define-data-var min-reputation-score uint u0)

;; Data Maps

;; Crop dataset information
(define-map datasets
  { dataset-id: uint }
  {
    farmer: principal,
    crop-type: (string-ascii 50),
    yield-amount: uint,
    acreage: uint,
    season: (string-ascii 20),
    year: uint,
    latitude: int,
    longitude: int,
    verified: bool,
    verification-count: uint,
    timestamp: uint,
    reward-amount: uint,
    reward-claimed: bool,
    data-hash: (buff 32)
  }
)

;; Verification records
(define-map verifications
  { verification-id: uint }
  {
    dataset-id: uint,
    validator: principal,
    approved: bool,
    verification-notes: (string-ascii 200),
    stake-amount: uint,
    timestamp: uint,
    reward-claimed: bool
  }
)

;; Validator information
(define-map validators
  { validator: principal }
  {
    total-verifications: uint,
    approved-count: uint,
    rejected-count: uint,
    reputation-score: uint,
    stake-balance: uint,
    is-active: bool
  }
)

;; Farmer reputation
(define-map farmer-reputation
  { farmer: principal }
  {
    total-submissions: uint,
    verified-submissions: uint,
    rejected-submissions: uint,
    reputation-score: uint,
    total-earnings: uint
  }
)

;; Data access permissions
(define-map data-access
  { researcher: principal, dataset-id: uint }
  {
    purchased: bool,
    price-paid: uint,
    purchase-timestamp: uint,
    access-expiry: uint
  }
)

;; Researcher profiles
(define-map researchers
  { researcher: principal }
  {
    total-purchases: uint,
    total-spent: uint,
    registration-timestamp: uint
  }
)

;; Dataset pricing
(define-map dataset-prices
  { dataset-id: uint }
  {
    base-price: uint,
    quality-multiplier: uint,
    is-available: bool
  }
)

;; Challenge records
(define-map challenges
  { challenge-id: uint }
  {
    verification-id: uint,
    challenger: principal,
    reason: (string-ascii 200),
    resolved: bool,
    resolution: (optional bool),
    timestamp: uint
  }
)

;; Dataset search index by crop type
(define-map crop-type-index
  { crop-type: (string-ascii 50), index: uint }
  { dataset-id: uint }
)

;; Private Functions

;; Calculate reward with reputation bonus
(define-private (calculate-reward (base-amount uint) (reputation uint))
  (let
    (
      (bonus-percentage (if (>= reputation u80) u20
                         (if (>= reputation u60) u15
                         (if (>= reputation u40) u10
                         (if (>= reputation u20) u5 u0)))))
      (multiplier (+ u100 bonus-percentage))
    )
    (/ (* base-amount multiplier) u100)
  )
)

;; Calculate validator reward
(define-private (calculate-validator-reward (base-amount uint))
  (/ (* base-amount (var-get validator-fee-percentage)) u100)
)

;; Calculate platform fee
(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-percentage)) u100)
)

;; Update farmer statistics
(define-private (update-farmer-stats (farmer principal) (verified bool))
  (let
    (
      (current-rep (default-to 
        { total-submissions: u0, verified-submissions: u0, rejected-submissions: u0, 
          reputation-score: u50, total-earnings: u0 }
        (map-get? farmer-reputation { farmer: farmer })))
      (new-total (+ (get total-submissions current-rep) u1))
      (new-verified (if verified (+ (get verified-submissions current-rep) u1) 
                                 (get verified-submissions current-rep)))
      (new-rejected (if verified (get rejected-submissions current-rep) 
                                 (+ (get rejected-submissions current-rep) u1)))
      (new-score (if (> new-total u0) 
                    (/ (* new-verified u100) new-total) u0))
    )
    (map-set farmer-reputation
      { farmer: farmer }
      {
        total-submissions: new-total,
        verified-submissions: new-verified,
        rejected-submissions: new-rejected,
        reputation-score: new-score,
        total-earnings: (get total-earnings current-rep)
      }
    )
  )
)

;; Update validator statistics
(define-private (update-validator-stats (validator principal) (approved bool))
  (let
    (
      (current-stats (default-to
        { total-verifications: u0, approved-count: u0, rejected-count: u0, 
          reputation-score: u50, stake-balance: u0, is-active: true }
        (map-get? validators { validator: validator })))
      (new-total (+ (get total-verifications current-stats) u1))
      (new-approved (if approved (+ (get approved-count current-stats) u1) 
                                 (get approved-count current-stats)))
      (new-rejected (if approved (get rejected-count current-stats) 
                                 (+ (get rejected-count current-stats) u1)))
      (new-score (if (> new-total u0) 
                    (/ (* new-approved u100) new-total) u0))
    )
    (map-set validators
      { validator: validator }
      {
        total-verifications: new-total,
        approved-count: new-approved,
        rejected-count: new-rejected,
        reputation-score: new-score,
        stake-balance: (get stake-balance current-stats),
        is-active: (get is-active current-stats)
      }
    )
  )
)

;; Public Functions

;; Submit crop data
(define-public (submit-crop-data 
  (crop-type (string-ascii 50))
  (yield-amount uint)
  (acreage uint)
  (season (string-ascii 20))
  (year uint)
  (latitude int)
  (longitude int)
  (data-hash (buff 32)))
  (let
    (
      (new-dataset-id (+ (var-get dataset-id-nonce) u1))
      (farmer tx-sender)
    )
    (asserts! (> yield-amount u0) err-invalid-data)
    (asserts! (> acreage u0) err-invalid-data)
    (asserts! (> year u2000) err-invalid-data)
    
    (map-set datasets
      { dataset-id: new-dataset-id }
      {
        farmer: farmer,
        crop-type: crop-type,
        yield-amount: yield-amount,
        acreage: acreage,
        season: season,
        year: year,
        latitude: latitude,
        longitude: longitude,
        verified: false,
        verification-count: u0,
        timestamp: stacks-block-height,
        reward-amount: (var-get base-reward),
        reward-claimed: false,
        data-hash: data-hash
      }
    )
    
    (update-farmer-stats farmer false)
    (var-set dataset-id-nonce new-dataset-id)
    (ok new-dataset-id)
  )
)

;; Register as validator
(define-public (register-validator (stake-amount uint))
  (let
    (
      (validator tx-sender)
    )
    (asserts! (>= stake-amount (var-get min-validator-stake)) err-insufficient-balance)
    
    (map-set validators
      { validator: validator }
      {
        total-verifications: u0,
        approved-count: u0,
        rejected-count: u0,
        reputation-score: u50,
        stake-balance: stake-amount,
        is-active: true
      }
    )
    (ok true)
  )
)

;; Verify submitted data
(define-public (verify-data 
  (dataset-id uint) 
  (approved bool) 
  (notes (string-ascii 200)))
  (let
    (
      (validator tx-sender)
      (dataset (unwrap! (map-get? datasets { dataset-id: dataset-id }) err-not-found))
      (validator-info (unwrap! (map-get? validators { validator: validator }) err-invalid-validator))
      (new-verification-id (+ (var-get verification-id-nonce) u1))
    )
    (asserts! (not (is-eq validator (get farmer dataset))) err-self-verification)
    (asserts! (not (get verified dataset)) err-already-verified)
    (asserts! (get is-active validator-info) err-unauthorized)
    
    (map-set verifications
      { verification-id: new-verification-id }
      {
        dataset-id: dataset-id,
        validator: validator,
        approved: approved,
        verification-notes: notes,
        stake-amount: (var-get min-validator-stake),
        timestamp: stacks-block-height,
        reward-claimed: false
      }
    )
    
    (map-set datasets
      { dataset-id: dataset-id }
      (merge dataset {
        verified: approved,
        verification-count: (+ (get verification-count dataset) u1)
      })
    )
    
    (update-farmer-stats (get farmer dataset) approved)
    (update-validator-stats validator approved)
    (var-set verification-id-nonce new-verification-id)
    
    (ok new-verification-id)
  )
)

;; Set dataset price
(define-public (set-dataset-price 
  (dataset-id uint) 
  (base-price uint) 
  (quality-multiplier uint))
  (let
    (
      (dataset (unwrap! (map-get? datasets { dataset-id: dataset-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get farmer dataset)) err-unauthorized)
    (asserts! (get verified dataset) err-not-verified)
    (asserts! (> base-price u0) err-invalid-price)
    
    (map-set dataset-prices
      { dataset-id: dataset-id }
      {
        base-price: base-price,
        quality-multiplier: quality-multiplier,
        is-available: true
      }
    )
    (ok true)
  )
)

;; Purchase data access
(define-public (purchase-data-access (dataset-id uint))
  (let
    (
      (researcher tx-sender)
      (dataset (unwrap! (map-get? datasets { dataset-id: dataset-id }) err-not-found))
      (pricing (unwrap! (map-get? dataset-prices { dataset-id: dataset-id }) err-not-found))
      (existing-access (map-get? data-access { researcher: researcher, dataset-id: dataset-id }))
      (final-price (/ (* (get base-price pricing) (get quality-multiplier pricing)) u100))
    )
    (asserts! (get verified dataset) err-not-verified)
    (asserts! (get is-available pricing) err-not-found)
    (asserts! (is-none existing-access) err-already-purchased)
    
    (map-set data-access
      { researcher: researcher, dataset-id: dataset-id }
      {
        purchased: true,
        price-paid: final-price,
        purchase-timestamp: stacks-block-height,
        access-expiry: (+ stacks-block-height u52560)
      }
    )
    
    (let
      (
        (researcher-profile (default-to
          { total-purchases: u0, total-spent: u0, registration-timestamp: stacks-block-height }
          (map-get? researchers { researcher: researcher })))
      )
      (map-set researchers
        { researcher: researcher }
        {
          total-purchases: (+ (get total-purchases researcher-profile) u1),
          total-spent: (+ (get total-spent researcher-profile) final-price),
          registration-timestamp: (get registration-timestamp researcher-profile)
        }
      )
    )
    
    (ok final-price)
  )
)

;; Claim farmer reward
(define-public (claim-farmer-reward (dataset-id uint))
  (let
    (
      (dataset (unwrap! (map-get? datasets { dataset-id: dataset-id }) err-not-found))
      (farmer (get farmer dataset))
      (farmer-rep (unwrap! (map-get? farmer-reputation { farmer: farmer }) err-not-found))
    )
    (asserts! (is-eq tx-sender farmer) err-unauthorized)
    (asserts! (get verified dataset) err-not-verified)
    (asserts! (not (get reward-claimed dataset)) err-already-claimed)
    
    (let
      (
        (reward (calculate-reward (get reward-amount dataset) (get reputation-score farmer-rep)))
      )
      (map-set datasets
        { dataset-id: dataset-id }
        (merge dataset { reward-claimed: true })
      )
      
      (map-set farmer-reputation
        { farmer: farmer }
        (merge farmer-rep { total-earnings: (+ (get total-earnings farmer-rep) reward) })
      )
      
      (ok reward)
    )
  )
)

;; Claim validator reward
(define-public (claim-validator-reward (verification-id uint))
  (let
    (
      (verification (unwrap! (map-get? verifications { verification-id: verification-id }) err-not-found))
      (validator (get validator verification))
      (dataset (unwrap! (map-get? datasets { dataset-id: (get dataset-id verification) }) err-not-found))
    )
    (asserts! (is-eq tx-sender validator) err-unauthorized)
    (asserts! (get approved verification) err-not-verified)
    (asserts! (not (get reward-claimed verification)) err-already-claimed)
    
    (let
      (
        (reward (calculate-validator-reward (get reward-amount dataset)))
      )
      (map-set verifications
        { verification-id: verification-id }
        (merge verification { reward-claimed: true })
      )
      
      (ok reward)
    )
  )
)

;; Challenge verification
(define-public (challenge-verification 
  (verification-id uint) 
  (reason (string-ascii 200)))
  (let
    (
      (verification (unwrap! (map-get? verifications { verification-id: verification-id }) err-not-found))
      (challenger tx-sender)
    )
    (ok true)
  )
)

;; Read-only Functions

;; Get dataset information
(define-read-only (get-dataset-info (dataset-id uint))
  (map-get? datasets { dataset-id: dataset-id })
)

;; Get verification information
(define-read-only (get-verification-info (verification-id uint))
  (map-get? verifications { verification-id: verification-id })
)

;; Get farmer reputation
(define-read-only (get-farmer-reputation (farmer principal))
  (map-get? farmer-reputation { farmer: farmer })
)

;; Get validator information
(define-read-only (get-validator-info (validator principal))
  (map-get? validators { validator: validator })
)

;; Check data access permission
(define-read-only (check-access-permission (researcher principal) (dataset-id uint))
  (match (map-get? data-access { researcher: researcher, dataset-id: dataset-id })
    access-info (ok (and (get purchased access-info) (< stacks-block-height (get access-expiry access-info))))
    (ok false)
  )
)

;; Get dataset price
(define-read-only (get-dataset-price (dataset-id uint))
  (map-get? dataset-prices { dataset-id: dataset-id })
)

;; Get researcher profile
(define-read-only (get-researcher-profile (researcher principal))
  (map-get? researchers { researcher: researcher })
)

;; Get total datasets count
(define-read-only (get-total-datasets)
  (ok (var-get dataset-id-nonce))
)

;; Get total verifications count
(define-read-only (get-total-verifications)
  (ok (var-get verification-id-nonce))
)

;; Get contract configuration
(define-read-only (get-contract-config)
  (ok {
    base-reward: (var-get base-reward),
    validator-fee-percentage: (var-get validator-fee-percentage),
    platform-fee-percentage: (var-get platform-fee-percentage),
    min-validator-stake: (var-get min-validator-stake),
    min-reputation-score: (var-get min-reputation-score)
  })
)

;; Admin Functions

;; Update base reward
(define-public (update-base-reward (new-reward uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set base-reward new-reward)
    (ok true)
  )
)

;; Update validator fee percentage
(define-public (update-validator-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u50) err-invalid-data)
    (var-set validator-fee-percentage new-fee)
    (ok true)
  )
)

;; Update platform fee percentage
(define-public (update-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u20) err-invalid-data)
    (var-set platform-fee-percentage new-fee)
    (ok true)
  )
)

;; Update minimum validator stake
(define-public (update-min-stake (new-stake uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set min-validator-stake new-stake)
    (ok true)
  )
)

;; title: agricultural-data-exchange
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

